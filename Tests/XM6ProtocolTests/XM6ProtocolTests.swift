import Foundation
import Testing

@testable import XM6Protocol

@Suite("MDR Framing & Stream Parser")
struct MDRFrameTests {
    @Test("Round-trip encodes and decodes payload with special escape bytes")
    func roundTripWithEscapeBytes() throws {
        // Contains 0x3C, 0x3D, 0x3E which must all be escaped on the wire
        let payload = Data([0x68, 0x3C, 0x3D, 0x3E, 0x00, 0xFF])
        let frame = MDRFrame(dataType: .dataMdr, sequenceNumber: 1, payload: payload)
        let wire = frame.encode()

        #expect(wire.first == MDRFrame.startMarker)
        #expect(wire.last == MDRFrame.endMarker)

        // Inner bytes must not contain unescaped 0x3C or 0x3E
        let inner = wire.dropFirst().dropLast()
        #expect(!inner.contains(MDRFrame.startMarker))
        #expect(!inner.contains(MDRFrame.endMarker))

        let decoded = try MDRFrame.decode(wire)
        #expect(decoded == frame)
    }

    @Test("Rejects corrupted checksum")
    func rejectsBadChecksum() {
        let frame = MDRFrame(dataType: .dataMdr, sequenceNumber: 0, payload: Data([0x22, 0x00]))
        var wire = frame.encode()
        // Flip a bit in the payload area (index 7)
        wire[7] ^= 0x01
        #expect(throws: ProtocolError.self) {
            _ = try MDRFrame.decode(wire)
        }
    }

    @Test("Stream parser handles 1-byte fragmentation, leading garbage, and coalesced frames")
    func streamParserFragmentationAndCoalescing() {
        let f1 = MDRFrame(dataType: .ack, sequenceNumber: 1)
        let f2 = MDRFrame(dataType: .dataMdr, sequenceNumber: 0, payload: Data([0x23, 0x00, 88, 0x01]))
        var combined = Data([0x99, 0xAA, 0xBB]) // leading noise
        combined.append(f1.encode())
        combined.append(f2.encode())

        var parser = MDRFrameParser()
        var decoded: [MDRFrame] = []
        for byte in combined {
            for result in parser.feed(Data([byte])) {
                if case .success(let frame) = result {
                    decoded.append(frame)
                }
            }
        }

        #expect(decoded == [f1, f2])
    }
}

@Suite("MDR V2 Command Codecs")
struct MDRCommandTests {
    @Test("Battery GET encode and RET decode")
    func batteryCodec() throws {
        #expect(OutgoingCommand.getBattery.encodePayload() == Data([0x22, 0x00]))

        let event = try MDRPayloadDecoder.decode(Data([0x23, 0x00, 76, 0x01]))
        #expect(event == .battery(BatteryStatus(level: 76, isCharging: true)))
    }

    @Test("Noise Control SET encode and RET/NTFY decode for XM6 (0x19) and legacy V2 (0x17)")
    func noiseControlCodec() throws {
        // XM6 0x19 (9-byte payload: [0x68, 0x19, valueChange(1), totalEffect(0/1), mode(0=ANC,1=ASM), voice, level, auto, sens])
        let setAncXM6 = OutgoingCommand.setNoiseControl(.noiseCanceling).encodePayload()
        #expect(setAncXM6 == Data([0x68, 0x19, 0x01, 0x01, 0x00, 0x00, 0x0F, 0x00, 0x00]))

        let setAmbientXM6 = OutgoingCommand.setNoiseControl(.ambientSound(level: 14, focusOnVoice: true, autoAmbient: true))
            .encodePayload()
        #expect(setAmbientXM6 == Data([0x68, 0x19, 0x01, 0x01, 0x01, 0x01, 14, 0x01, 0x00]))

        let setOffXM6 = OutgoingCommand.setNoiseControl(.off).encodePayload()
        #expect(setOffXM6 == Data([0x68, 0x19, 0x01, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00]))

        // Real captured XM6 ANC frame: 69 19 01 01 00 00 0F 00 00
        let ntfyAncXM6 = try MDRPayloadDecoder.decode(Data([0x69, 0x19, 0x01, 0x01, 0x00, 0x00, 0x0F, 0x00, 0x00]))
        #expect(ntfyAncXM6 == .noiseControl(.noiseCanceling, inquiredType: 0x19))

        // XM6 Ambient frame: 69 19 01 01 01 01 0F 01 00
        let ntfyAmbientXM6 = try MDRPayloadDecoder.decode(Data([0x69, 0x19, 0x01, 0x01, 0x01, 0x01, 0x0F, 0x01, 0x00]))
        #expect(
            ntfyAmbientXM6 == .noiseControl(.ambientSound(level: 15, focusOnVoice: true, autoAmbient: true), inquiredType: 0x19))

        // Real captured XM6 Off frame: 67 19 01 00 00 00 0F 00 00
        let retOffXM6 = try MDRPayloadDecoder.decode(Data([0x67, 0x19, 0x01, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00]))
        #expect(retOffXM6 == .noiseControl(.off, inquiredType: 0x19))

        let ntfyOffLegacy = try MDRPayloadDecoder.decode(Data([0x69, 0x17, 0x01, 0x00, 0x00, 0x00, 0x00]))
        #expect(ntfyOffLegacy == .noiseControl(.off, inquiredType: 0x17))
    }

    @Test("10-Band Equalizer encode and decode")
    func equalizerCodec() throws {
        let gains = [-6, -3, 0, 2, 4, 6, 3, 1, -2, -5]
        let payload = OutgoingCommand.setEqualizerCustom(preset: .custom1, bands: gains).encodePayload()
        #expect(payload.prefix(4) == Data([0x58, 0x00, 0xA0, 10]))
        #expect(Array(payload.dropFirst(4)) == [0, 3, 6, 8, 10, 12, 9, 7, 4, 1])

        var response = Data([0x57, 0x00, 0xA0, 10])
        response.append(contentsOf: [0, 3, 6, 8, 10, 12, 9, 7, 4, 1])
        let decoded = try MDRPayloadDecoder.decode(response)
        #expect(decoded == .equalizer(EqualizerState(preset: .custom1, bands: gains)))
    }

    @Test("Curated XM6 EQ profiles all have 10 valid bands")
    func curatedEQProfilesValid() {
        #expect(!CuratedEQProfile.xm6Profiles.isEmpty)
        for profile in CuratedEQProfile.xm6Profiles {
            #expect(profile.bands.count == EqualizerState.bandCount)
            for gain in profile.bands {
                #expect(gain >= EqualizerState.minGain && gain <= EqualizerState.maxGain)
            }
        }
    }

    @Test("Smart features codecs (DSEE, Speak-to-Chat, Multipoint, Auto Power Off, Audio Codec)")
    func smartFeaturesCodecs() throws {
        #expect(OutgoingCommand.getAudioCodec.encodePayload() == Data([0x12, 0x02]))
        #expect(try MDRPayloadDecoder.decode(Data([0x13, 0x02, 0x02])) == .audioCodec(.aac))
        #expect(try MDRPayloadDecoder.decode(Data([0x15, 0x02, 0x10])) == .audioCodec(.ldac))
        #expect(try MDRPayloadDecoder.decode(Data([0x15, 0x02, 0x01])) == .audioCodec(.sbc))
        #expect(try MDRPayloadDecoder.decode(Data([0xE7, 0x01, 0x01])) == .dseeExtreme(true))
        #expect(try MDRPayloadDecoder.decode(Data([0xF7, 0x05, 0x01])) == .speakToChat(true))
        #expect(try MDRPayloadDecoder.decode(Data([0xF7, 0x06, 0x00])) == .pauseWhenRemoved(false))
        #expect(try MDRPayloadDecoder.decode(Data([0xF7, 0x0B, 0x01])) == .multipoint(true))
        #expect(try MDRPayloadDecoder.decode(Data([0x23, 0x05, 0x02])) == .autoPowerOff(.offAfter30Min))
    }
}

@Suite("MDRSession ARQ State Machine")
struct MDRSessionTests {
    @Test("Stop-and-wait ARQ alternates sequence bits and flushes queued commands on ACK")
    func arqSequenceAndQueueing() {
        var session = MDRSession()

        // Enqueue 2 commands: only first should be sent immediately with seq=0
        let firstEffects = session.enqueue([.getBattery, .getNoiseControl()])
        let firstSends = firstEffects.compactMap { effect -> Data? in
            if case .sendWireData(let data, _) = effect { return data }
            return nil
        }
        #expect(firstSends.count == 1)
        #expect(session.inFlight?.frame.sequenceNumber == 0)
        #expect(session.pendingQueue.count == 1)

        // Device ACKs with nextSeq=1 -> second command is flushed with seq=1
        let ack1 = MDRFrame.ack(forReceivedSequence: 0).encode()
        let secondEffects = session.receive(ack1)
        let secondSends = secondEffects.compactMap { effect -> Data? in
            if case .sendWireData(let data, _) = effect { return data }
            return nil
        }
        #expect(secondSends.count == 1)
        #expect(session.inFlight?.frame.sequenceNumber == 1)
        #expect(session.pendingQueue.isEmpty)

        // Device ACKs with nextSeq=0 -> idle
        let ack2 = MDRFrame.ack(forReceivedSequence: 1).encode()
        _ = session.receive(ack2)
        #expect(session.inFlight == nil)
        #expect(session.txSequence == 0)
    }

    @Test("Incoming notification sends ACK and updates HeadsetState")
    func incomingNotificationUpdatesStateAndAcks() throws {
        var session = MDRSession()
        let batteryFrame = MDRFrame(dataType: .dataMdr, sequenceNumber: 1, payload: Data([0x24, 0x00, 91, 0x00]))

        let effects = session.receive(batteryFrame.encode())
        #expect(session.state.battery == BatteryStatus(level: 91, isCharging: false))

        let sentAcks = effects.compactMap { effect -> MDRFrame? in
            if case .sendWireData(let data, _) = effect {
                return try? MDRFrame.decode(data)
            }
            return nil
        }
        #expect(sentAcks == [MDRFrame(dataType: .ack, sequenceNumber: 0)])
    }

    @Test("ACK timeout retries then advances queue without wedging")
    func ackTimeoutRetriesAndAdvances() {
        var session = MDRSession(maxRetries: 1)
        _ = session.enqueue([.getBattery, .getNoiseControl()])
        #expect(session.inFlight?.command == .getBattery)

        // First timeout triggers 1 retry
        let retryEffects = session.handleAckTimeout()
        let retryWire = retryEffects.filter {
            if case .sendWireData = $0 { return true }
            return false
        }
        #expect(retryWire.count == 1)
        #expect(session.inFlight?.command == .getBattery)

        // Second timeout drops timed-out command and flushes next command
        let dropEffects = session.handleAckTimeout()
        let hasTimeoutError = dropEffects.contains {
            if case .protocolError(.ackTimeout(let cmd)) = $0 {
                return cmd == MDRCommandID.powerGetParam.rawValue
            }
            return false
        }
        #expect(hasTimeoutError)
        #expect(session.inFlight?.command == .getNoiseControl())
    }
}
