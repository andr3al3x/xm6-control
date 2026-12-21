import Foundation
import Testing
import XM6Protocol

@Suite("MDRSession ARQ State Machine")
struct MDRSessionTests {
    private func sentFrames(in effects: [SessionEffect]) throws -> [MDRFrame] {
        var frames: [MDRFrame] = []
        for effect in effects {
            if case .sendWireData(let data, _, _) = effect {
                frames.append(try MDRFrame.decode(data))
            }
        }
        return frames
    }

    @Test("Stop-and-wait ARQ alternates sequence bits 0 -> 1 -> 0 with ACK timer effects")
    func arqSequenceAlternationAndTimers() throws {
        var session = MDRSession()

        let effects0 = session.enqueue([.getBattery, .getNoiseControl(), .getEqualizer])
        let sent0 = try sentFrames(in: effects0)
        #expect(sent0.count == 1)
        #expect(sent0.first?.sequenceNumber == 0)
        #expect(sent0.first?.payload == OutgoingCommand.getBattery.encodePayload())
        #expect(effects0.contains(.startAckTimer))
        #expect(!effects0.contains(.cancelAckTimer))

        let effects1 = session.receive(MDRFrame.ack(forReceivedSequence: 0).encode())
        let sent1 = try sentFrames(in: effects1)
        #expect(effects1.contains(.cancelAckTimer))
        #expect(effects1.contains(.startAckTimer))
        #expect(sent1.count == 1)
        #expect(sent1.first?.sequenceNumber == 1)
        #expect(sent1.first?.payload == OutgoingCommand.getNoiseControl().encodePayload())

        let effects2 = session.receive(MDRFrame.ack(forReceivedSequence: 1).encode())
        let sent2 = try sentFrames(in: effects2)
        #expect(effects2.contains(.cancelAckTimer))
        #expect(effects2.contains(.startAckTimer))
        #expect(sent2.count == 1)
        #expect(sent2.first?.sequenceNumber == 0)
        #expect(sent2.first?.payload == OutgoingCommand.getEqualizer.encodePayload())

        let effects3 = session.receive(MDRFrame.ack(forReceivedSequence: 0).encode())
        #expect(effects3.contains(.cancelAckTimer))
        #expect(!effects3.contains(.startAckTimer))
        #expect(try sentFrames(in: effects3).isEmpty)
    }

    @Test("Wrong-sequence ACK is ignored and does not cancel timer or flush next command")
    func wrongSequenceAckIsIgnored() throws {
        var session = MDRSession()
        _ = session.enqueue([.getBattery, .getEqualizer])

        // In-flight command has seq=0, so valid ACK carries nextSeq=1; seq=0 must be ignored
        let wrongAckEffects = session.receive(MDRFrame(dataType: .ack, sequenceNumber: 0).encode())
        #expect(!wrongAckEffects.contains(.cancelAckTimer))
        #expect(!wrongAckEffects.contains(.startAckTimer))
        #expect(try sentFrames(in: wrongAckEffects).isEmpty)

        // Matching ACK (nextSeq=1) cancels timer and flushes second command with seq=1
        let validAckEffects = session.receive(MDRFrame(dataType: .ack, sequenceNumber: 1).encode())
        let sent = try sentFrames(in: validAckEffects)
        #expect(validAckEffects.contains(.cancelAckTimer))
        #expect(sent.count == 1)
        #expect(sent.first?.sequenceNumber == 1)
        #expect(sent.first?.payload == OutgoingCommand.getEqualizer.encodePayload())
    }

    @Test("Incoming frame emits ACK, updates state, and emits handshakeCompleted once")
    func incomingFrameAcksAndCompletesHandshakeOnce() throws {
        var session = MDRSession()
        #expect(!session.hasCompletedHandshake)

        let batteryFrame = MDRFrame(dataType: .dataMdr, sequenceNumber: 1, payload: Data([0x25, 0x00, 91, 0x00]))
        let firstEffects = session.receive(batteryFrame.encode())

        #expect(try sentFrames(in: firstEffects) == [MDRFrame(dataType: .ack, sequenceNumber: 0)])
        #expect(session.hasCompletedHandshake)
        #expect(session.state.battery == BatteryStatus(level: 91, isCharging: false))
        #expect(session.confirmedState.battery == BatteryStatus(level: 91, isCharging: false))
        #expect(firstEffects.contains(.handshakeCompleted))
        #expect(firstEffects.contains(.receivedEvent(.battery(BatteryStatus(level: 91, isCharging: false)))))

        let codecFrame = MDRFrame(dataType: .dataMdr, sequenceNumber: 0, payload: Data([0x13, 0x02, 0x10]))
        let secondEffects = session.receive(codecFrame.encode())

        #expect(try sentFrames(in: secondEffects) == [MDRFrame(dataType: .ack, sequenceNumber: 1)])
        #expect(session.hasCompletedHandshake)
        #expect(!secondEffects.contains(.handshakeCompleted))
        #expect(session.state.audioCodec == .ldac)
    }

    @Test("Duplicate incoming frame emits ACK without re-applying or re-emitting receivedEvent")
    func duplicateIncomingFrameAcksWithoutReapplying() throws {
        var session = MDRSession()
        let firstFrame = MDRFrame(dataType: .dataMdr, sequenceNumber: 1, payload: Data([0x25, 0x00, 80, 0x00]))
        _ = session.receive(firstFrame.encode())

        // Same sequence bit (1) with different payload simulates a duplicate/retransmission
        let duplicateFrame = MDRFrame(dataType: .dataMdr, sequenceNumber: 1, payload: Data([0x25, 0x00, 50, 0x01]))
        let dupEffects = session.receive(duplicateFrame.encode())

        #expect(try sentFrames(in: dupEffects) == [MDRFrame(dataType: .ack, sequenceNumber: 0)])
        #expect(!dupEffects.contains(.stateChanged))
        let hasEvent = dupEffects.contains { effect in
            if case .receivedEvent = effect { return true }
            return false
        }
        #expect(!hasEvent)
        #expect(session.state.battery == BatteryStatus(level: 80, isCharging: false))
    }

    @Test("Unsupported dataType (dataCommon) is ACKed safely while Table 2 updates Multipoint")
    func table2AndUnsupportedDataTypesHandledSafely() throws {
        var session = MDRSession()
        let commonFrame = MDRFrame(dataType: .dataCommon, sequenceNumber: 0, payload: Data([0xFF, 0x01, 0x02]))
        let commonEffects = session.receive(commonFrame.encode())

        #expect(try sentFrames(in: commonEffects) == [MDRFrame(dataType: .ack, sequenceNumber: 1)])
        #expect(!session.hasCompletedHandshake)
        let hasEventOrError = commonEffects.contains { effect in
            switch effect {
            case .receivedEvent, .protocolError:
                return true
            default:
                return false
            }
        }
        #expect(!hasEventOrError)

        // Table 2 (0x0E) Multipoint RET frame updates confirmed state
        let multipointFrame = MDRFrame(dataType: .dataMdrNo2, sequenceNumber: 1, payload: Data([0x37, 0x01, 0x01]))
        let mpEffects = session.receive(multipointFrame.encode())
        #expect(try sentFrames(in: mpEffects) == [MDRFrame(dataType: .ack, sequenceNumber: 0)])
        #expect(session.confirmedState.smartFeatures.multipointEnabled == true)
    }

    @Test("Pending user mutation survives unrelated NTFY and rolls back on send failure")
    func optimisticStateSurvivesNotificationAndRollsBackOnSendFailure() {
        var session = MDRSession(initialState: HeadsetState(noiseControl: .noiseCanceling))
        let pendingMode = NoiseControlMode.ambientSound(level: 12, focusOnVoice: true, autoAmbient: true)

        let enqueueEffects = session.enqueue([.setNoiseControl(pendingMode)])
        #expect(enqueueEffects.contains(.stateChanged))
        #expect(session.state.noiseControl == pendingMode)
        #expect(session.confirmedState.noiseControl == .noiseCanceling)

        // Unrelated battery NTFY updates confirmed battery without clobbering pending noiseControl
        let batteryNtfy = MDRFrame(dataType: .dataMdr, sequenceNumber: 0, payload: Data([0x25, 0x00, 85, 0x01]))
        _ = session.receive(batteryNtfy.encode())
        #expect(session.confirmedState.battery == BatteryStatus(level: 85, isCharging: true))
        #expect(session.state.battery == BatteryStatus(level: 85, isCharging: true))
        #expect(session.state.noiseControl == pendingMode)

        // Transport send failure rolls back pending noiseControl while preserving confirmed battery
        let failureEffects = session.handleSendFailure()
        #expect(failureEffects.contains(.cancelAckTimer))
        #expect(failureEffects.contains(.stateChanged))
        #expect(session.state.noiseControl == .noiseCanceling)
        #expect(session.state.battery == BatteryStatus(level: 85, isCharging: true))
    }

    @Test("Pending user mutation rolls back to confirmedState on final ACK timeout")
    func optimisticStateRollsBackOnFinalAckTimeout() throws {
        var session = MDRSession(initialState: HeadsetState(noiseControl: .noiseCanceling), maxRetries: 1)
        let pendingMode = NoiseControlMode.ambientSound(level: 10, focusOnVoice: false, autoAmbient: false)

        _ = session.enqueue([.setNoiseControl(pendingMode)])
        #expect(session.state.noiseControl == pendingMode)

        // First timeout retries; optimistic state remains active
        let retryEffects = session.handleAckTimeout()
        #expect(try sentFrames(in: retryEffects).count == 1)
        #expect(retryEffects.contains(.startAckTimer))
        #expect(session.state.noiseControl == pendingMode)

        // Final timeout emits ackTimeout error and rolls back state to confirmedState
        let finalEffects = session.handleAckTimeout()
        #expect(finalEffects.contains(.cancelAckTimer))
        #expect(finalEffects.contains(.stateChanged))
        #expect(finalEffects.contains(.protocolError(.ackTimeout(command: MDRCommandID.ncAsmSetParam.rawValue))))
        #expect(session.state.noiseControl == .noiseCanceling)
    }

    @Test("Queued setNoiseControl mutations coalesce so only the latest value is sent next")
    func queueCoalescesNoiseControlMutations() throws {
        var session = MDRSession()
        _ = session.enqueue([.getBattery])

        let latestMode = NoiseControlMode.ambientSound(level: 18, focusOnVoice: true, autoAmbient: true)
        _ = session.enqueue([.setNoiseControl(.off)])
        _ = session.enqueue([.setNoiseControl(.ambientSound(level: 5, focusOnVoice: false, autoAmbient: false))])
        _ = session.enqueue([.setNoiseControl(latestMode)])

        // ACK in-flight getBattery -> only the latest setNoiseControl should be flushed
        let nextEffects = session.receive(MDRFrame.ack(forReceivedSequence: 0).encode())
        let sentNext = try sentFrames(in: nextEffects)
        #expect(sentNext.count == 1)
        #expect(sentNext.first?.sequenceNumber == 1)
        #expect(sentNext.first?.payload == OutgoingCommand.setNoiseControl(latestMode).encodePayload())

        // ACK latest setNoiseControl -> only its read-back follows and state is confirmed
        let doneEffects = session.receive(MDRFrame.ack(forReceivedSequence: 1).encode())
        #expect(try sentFrames(in: doneEffects).map(\.payload) == [OutgoingCommand.getNoiseControl().encodePayload()])
        #expect(session.confirmedState.noiseControl == latestMode)
    }

    @Test("reset clears state, confirmedState, handshake flag, and cancels active ACK timer")
    func resetClearsSessionAndCancelsAckTimer() {
        var session = MDRSession()
        let batteryFrame = MDRFrame(dataType: .dataMdr, sequenceNumber: 0, payload: Data([0x23, 0x00, 64, 0x01]))
        _ = session.receive(batteryFrame.encode())
        _ = session.enqueue([.setNoiseControl(.noiseCanceling)])

        #expect(session.hasCompletedHandshake)
        #expect(session.confirmedState.battery != nil)

        let resetEffects = session.reset()
        #expect(resetEffects.contains(.cancelAckTimer))
        #expect(resetEffects.contains(.stateChanged))
        #expect(session.confirmedState == HeadsetState())
        #expect(session.state == HeadsetState())
        #expect(!session.hasCompletedHandshake)

        // Second reset when already clean emits no effects
        #expect(session.reset().isEmpty)
    }
}
