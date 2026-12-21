import Foundation
import Testing
import XM6Protocol

@Suite("MDRSession read-back, queueing and unknown state")
struct MDRSessionSyncTests {
    private func commandPayloads(in effects: [SessionEffect]) throws -> [Data] {
        var payloads: [Data] = []
        for effect in effects {
            if case .sendWireData(let data, _, _) = effect {
                let frame = try MDRFrame.decode(data)
                if frame.dataType != .ack {
                    payloads.append(frame.payload)
                }
            }
        }
        return payloads
    }

    /// ACKs every command the session sends, starting with those in `effects`, and returns their payloads in order.
    private func drain(_ session: inout MDRSession, from effects: [SessionEffect]) throws -> [Data] {
        var sent: [Data] = []
        var pending = effects
        while let effect = pending.first {
            pending.removeFirst()
            guard case .sendWireData(let data, _, _) = effect else { continue }
            let frame = try MDRFrame.decode(data)
            guard frame.dataType != .ack else { continue }
            sent.append(frame.payload)
            pending += session.receive(MDRFrame.ack(forReceivedSequence: frame.sequenceNumber).encode())
        }
        return sent
    }

    private func notify(
        _ session: inout MDRSession, _ bytes: [UInt8], seq: UInt8 = 0, dataType: MDRDataType = .dataMdr
    ) -> [SessionEffect] {
        session.receive(MDRFrame(dataType: dataType, sequenceNumber: seq, payload: Data(bytes)).encode())
    }

    private var flatEQReport: [UInt8] { [0x57, 0x00, 0xA1, 10] + Array(repeating: 6, count: 10) }

    @Test("ACKed SET queues the matching GET")
    func ackedSetQueuesReadBack() throws {
        var session = MDRSession()
        let sent = try drain(&session, from: session.enqueue([.setDSEE(true)]))
        #expect(sent == [OutgoingCommand.setDSEE(true), .getDSEE].map { $0.encodePayload() })
    }

    @Test("SET that exhausts its retries queues the matching GET")
    func timedOutSetQueuesReadBack() throws {
        var session = MDRSession(maxRetries: 0)
        _ = session.enqueue([.setSpeakToChat(true)])
        let effects = session.handleAckTimeout()
        #expect(try commandPayloads(in: effects) == [OutgoingCommand.getSpeakToChat.encodePayload()])
    }

    @Test("A drag reads back once, after the newest SET")
    func dragReadsBackOnlyAfterNewestSet() throws {
        var session = MDRSession()
        let first = session.enqueue([.setNoiseControl(.ambientSound(level: 4, focusOnVoice: false))])
        _ = session.enqueue([.setNoiseControl(.ambientSound(level: 9, focusOnVoice: false))])
        let last = OutgoingCommand.setNoiseControl(.ambientSound(level: 12, focusOnVoice: false))
        _ = session.enqueue([last])

        let sent = try drain(&session, from: first)

        #expect(sent.count == 3)
        #expect(sent.dropFirst().first == last.encodePayload())
        #expect(sent.last == OutgoingCommand.getNoiseControl().encodePayload())
    }

    @Test("A corrective NTFY arriving before the ACK is not overwritten by the ACK")
    func correctiveNotificationSurvivesAck() {
        var session = MDRSession()
        _ = session.enqueue([.setDSEE(true)])
        _ = notify(&session, [0xE9, 0x01, 0x00])
        _ = session.receive(MDRFrame.ack(forReceivedSequence: 0).encode())
        #expect(session.state.smartFeatures.dseeExtremeEnabled == false)
    }

    @Test("A NTFY echoing the previous SET does not override the SET now in flight")
    func echoOfPreviousSetDoesNotSupersede() {
        var session = MDRSession()
        let newest = NoiseControlMode.ambientSound(level: 12, focusOnVoice: false)
        _ = session.enqueue([.setNoiseControl(.ambientSound(level: 4, focusOnVoice: false))])
        _ = session.enqueue([.setNoiseControl(newest)])
        _ = session.receive(MDRFrame.ack(forReceivedSequence: 0).encode())
        _ = notify(&session, [0x69, 0x19, 0x01, 0x01, 0x01, 0x00, 0x04, 0x00, 0x00])
        _ = session.receive(MDRFrame.ack(forReceivedSequence: 1).encode())
        #expect(session.state.noiseControl == newest)
    }

    @Test("A NTFY echoing the previous preset SET does not revert the preset now in flight")
    func echoOfPreviousPresetDoesNotRevertNewest() {
        var session = MDRSession()
        _ = session.enqueue([.setEqualizerPreset(.mellow)])
        _ = session.enqueue([.setEqualizerPreset(.bright)])
        _ = session.receive(MDRFrame.ack(forReceivedSequence: 0).encode())
        _ = notify(&session, [0x59, 0x00, 0x03, 0x0A] + Array(repeating: 6, count: 10))
        _ = session.receive(MDRFrame.ack(forReceivedSequence: 1).encode())
        #expect(session.state.equalizer?.preset == .bright)
    }

    @Test("An unchanged value for another setting than the previous SET is still a correction")
    func unchangedValueOfAnotherSettingIsACorrection() {
        var session = MDRSession()
        _ = notify(&session, [0xF9, 0x0C, 0x01, 0x01])
        _ = session.enqueue([.setDSEE(true), .setSpeakToChat(true)])
        _ = session.receive(MDRFrame.ack(forReceivedSequence: 0).encode())
        _ = notify(&session, [0xF9, 0x0C, 0x01, 0x01], seq: 1)
        _ = session.receive(MDRFrame.ack(forReceivedSequence: 1).encode())
        #expect(session.state.smartFeatures.speakToChatEnabled == false)
    }

    @Test(
        "ANC and Off replacing a queued ambient change send its settings",
        arguments: [NoiseControlMode.noiseCanceling, .off])
    func nonAmbientSetsCarryQueuedAmbientSettings(mode: NoiseControlMode) throws {
        var session = MDRSession()
        let first = session.enqueue([.getBattery])
        _ = session.enqueue([.setNoiseControl(.ambientSound(level: 9, focusOnVoice: true))])
        _ = session.enqueue([.setNoiseControl(mode)])

        let sent = try drain(&session, from: first)

        #expect(Array(sent.dropFirst().first?.dropFirst(5) ?? Data()) == [0x01, 0x09, 0x00, 0x00])
        #expect(session.state.ambientSettings == AmbientSettings(level: 9, focusOnVoice: true, autoAmbient: false))
    }

    @Test("Two consecutive commands exhausting their retries report the link unresponsive")
    func consecutiveExhaustionsReportUnresponsiveLink() {
        var session = MDRSession(maxRetries: 0)
        _ = session.enqueue([.getBattery, .getDSEE])
        #expect(!session.handleAckTimeout().contains(.linkUnresponsive))
        #expect(session.handleAckTimeout().contains(.linkUnresponsive))
    }

    @Test("A valid received frame resets the unresponsive-link count")
    func receivedFrameResetsUnresponsiveCount() {
        var session = MDRSession(maxRetries: 0)
        _ = session.enqueue([.getBattery, .getDSEE])
        _ = session.handleAckTimeout()
        _ = notify(&session, [0x25, 0x00, 50, 0x00])
        #expect(!session.handleAckTimeout().contains(.linkUnresponsive))
    }

    @Test("Identical queued GETs are sent once")
    func identicalQueuedGetsAreDeduplicated() throws {
        var session = MDRSession()
        let first = session.enqueue([.getDSEE, .getBattery])
        _ = session.enqueue([.getBattery])
        let sent = try drain(&session, from: first)
        #expect(sent == [OutgoingCommand.getDSEE, .getBattery].map { $0.encodePayload() })
    }

    @Test("Queued EQ writes to different slots are all sent")
    func queuedWritesToDifferentSlotsAreKept() throws {
        var session = MDRSession()
        let slot1 = OutgoingCommand.setEqualizerCustom(preset: .custom1, bands: Array(repeating: 1, count: 10))
        let slot2 = OutgoingCommand.setEqualizerCustom(preset: .custom2, bands: Array(repeating: 2, count: 10))
        let first = session.enqueue([.getBattery])
        _ = session.enqueue([slot1, slot2])
        let sent = try drain(&session, from: first)
        #expect(Array(sent.dropFirst().prefix(2)) == [slot1, slot2].map { $0.encodePayload() })
    }

    @Test("A preset selection does not drop a queued band write and is applied after it")
    func presetSelectionKeepsQueuedBandWrite() throws {
        var session = MDRSession()
        let write = OutgoingCommand.setEqualizerCustom(preset: .custom1, bands: Array(repeating: 1, count: 10))
        let first = session.enqueue([.getBattery])
        _ = session.enqueue([.setEqualizerPreset(.mellow), write, .setEqualizerPreset(.bright)])
        let sent = try drain(&session, from: first)
        #expect(Array(sent.dropFirst().prefix(2)) == [write, .setEqualizerPreset(.bright)].map { $0.encodePayload() })
    }

    @Test("Selecting another preset leaves its bands unknown until the headset reports them")
    func presetChangeLeavesBandsUnknown() {
        var session = MDRSession()
        _ = notify(&session, flatEQReport)
        _ = session.enqueue([.setEqualizerPreset(.bright)])
        #expect(session.state.equalizer?.preset == .bright)
        #expect(session.state.equalizer?.bands == nil)
    }

    @Test(
        "ANC and Off SETs send the last reported ambient settings",
        arguments: [NoiseControlMode.noiseCanceling, .off])
    func nonAmbientSetsKeepAmbientSettings(mode: NoiseControlMode) throws {
        var session = MDRSession()
        _ = notify(&session, [0x69, 0x19, 0x01, 0x01, 0x00, 0x01, 0x07, 0x01, 0x00])

        let payloads = try commandPayloads(in: session.enqueue([.setNoiseControl(mode)]))

        #expect(Array(payloads.first?.dropFirst(5) ?? Data()) == [0x01, 0x07, 0x01, 0x00])
    }

    @Test("An unknown NC mode clears the displayed mode")
    func unknownNoiseControlModeIsUnknown() {
        var session = MDRSession()
        _ = notify(&session, [0x69, 0x19, 0x01, 0x01, 0x00])
        _ = notify(&session, [0x69, 0x19, 0x01, 0x01, 0x05, 0x00, 0x07, 0x00, 0x00], seq: 1)
        #expect(session.state.noiseControl == nil)
    }

    @Test("Outgoing frames are typed as ACK or command")
    func outgoingFramesCarryTheirKind() {
        var session = MDRSession()
        let effects = session.enqueue([.getBattery]) + notify(&session, [0x25, 0x00, 50, 0x00])
        let kinds = effects.compactMap { effect -> OutgoingFrameKind? in
            if case .sendWireData(_, let kind, _) = effect { return kind }
            return nil
        }
        #expect(kinds == [.command, .ack])
    }

    @Test("An unrecognised charging byte keeps the level and leaves charging unknown")
    func unknownChargingByteIsUnknown() {
        var session = MDRSession()
        _ = notify(&session, [0x25, 0x00, 80, 0x03])
        #expect(session.state.battery?.level == 80)
        #expect(session.state.battery?.isCharging == nil)
    }
}
