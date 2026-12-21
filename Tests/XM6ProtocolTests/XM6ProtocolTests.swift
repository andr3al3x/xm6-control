import Foundation
import Testing
import XM6Protocol

@Suite("MDR Framing & Stream Parser")
struct MDRFrameTests {
    @Test("Round-trip encodes and decodes payload with special escape bytes")
    func roundTripWithEscapeBytes() throws {
        let payload = Data([0x68, 0x3C, 0x3D, 0x3E, 0x00, 0xFF])
        let frame = MDRFrame(dataType: .dataMdr, sequenceNumber: 1, payload: payload)
        let wire = frame.encode()

        #expect(wire.first == MDRFrame.startMarker)
        #expect(wire.last == MDRFrame.endMarker)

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
        wire[7] ^= 0x01

        #expect {
            _ = try MDRFrame.decode(wire)
        } throws: { error in
            if case ProtocolError.checksumMismatch = error {
                return true
            }
            return false
        }
    }

    @Test("Rejects sequence number greater than 1 with invalidSequenceNumber")
    func rejectsInvalidSequenceNumber() {
        let body = Data([MDRDataType.dataMdr.rawValue, 0x02, 0x00, 0x00, 0x00, 0x00])
        let checksum = MDRFrame.computeChecksum(body)
        var wire = Data([MDRFrame.startMarker])
        wire.append(body)
        wire.append(checksum)
        wire.append(MDRFrame.endMarker)

        #expect(throws: ProtocolError.invalidSequenceNumber(0x02)) {
            _ = try MDRFrame.decode(wire)
        }
    }

    @Test("Rejects oversized frame with frameTooLarge and recovers cleanly for next frame")
    func rejectsOversizedFrameAndRecovers() {
        var parser = MDRFrameParser(maxFrameBytes: 16)
        let validFrame = MDRFrame(dataType: .dataMdr, sequenceNumber: 1, payload: Data([0x22, 0x00]))

        var stream = Data([MDRFrame.startMarker])
        stream.append(Data(repeating: 0x01, count: 16))
        stream.append(validFrame.encode())

        let results = parser.feed(stream)
        #expect(results == [.failure(.frameTooLarge(maxBytes: 16)), .success(validFrame)])
    }

    @Test("Recovers mid-frame when a new start marker arrives before end marker")
    func midFrameRecoveryOnNewStartMarker() {
        var parser = MDRFrameParser()
        let validFrame = MDRFrame(dataType: .dataMdr, sequenceNumber: 0, payload: Data([0x23, 0x00, 75, 0x00]))

        var stream = Data([MDRFrame.startMarker, 0x0C, 0x00, 0x00, 0x00])
        stream.append(validFrame.encode())

        let results = parser.feed(stream)
        #expect(results == [.success(validFrame)])
    }

    @Test("Stream parser handles 1-byte fragmentation, leading garbage, and coalesced frames")
    func streamParserFragmentationAndCoalescing() {
        let frame1 = MDRFrame(dataType: .ack, sequenceNumber: 1)
        let frame2 = MDRFrame(dataType: .dataMdr, sequenceNumber: 0, payload: Data([0x23, 0x00, 88, 0x01]))

        var combined = Data([0x99, 0xAA, 0xBB])
        combined.append(frame1.encode())
        combined.append(frame2.encode())

        var parser = MDRFrameParser()
        var decoded: [MDRFrame] = []
        for byte in combined {
            for result in parser.feed(Data([byte])) {
                if case .success(let frame) = result {
                    decoded.append(frame)
                }
            }
        }

        #expect(decoded == [frame1, frame2])
    }
}

@Suite("MDR V2 Command Codecs")
struct MDRCommandTests {
    @Test("Battery GET encode")
    func batteryQuery() {
        #expect(OutgoingCommand.getBattery.encodePayload() == Data([0x22, 0x00]))
    }

    @Test("Audio Codec GET/RET/NTFY and unknown codec preservation")
    func audioCodec() throws {
        #expect(OutgoingCommand.getAudioCodec.encodePayload() == Data([0x12, 0x02]))
        #expect(try MDRPayloadDecoder.decode(Data([0x13, 0x02, 0x02])) == .audioCodec(.aac))
        #expect(try MDRPayloadDecoder.decode(Data([0x15, 0x02, 0x10])) == .audioCodec(.ldac))
        #expect(try MDRPayloadDecoder.decode(Data([0x15, 0x02, 0x01])) == .audioCodec(.sbc))
        #expect(try MDRPayloadDecoder.decode(Data([0x13, 0x02, 0x77])) == .audioCodec(.unknown(0x77)))
    }

    @Test("DSEE, Multipoint and connected devices codecs")
    func smartFeaturesCodecs() throws {
        #expect(OutgoingCommand.getDSEE.encodePayload() == Data([0xE6, 0x01]))
        #expect(OutgoingCommand.setDSEE(true).encodePayload() == Data([0xE8, 0x01, 0x01]))
        #expect(try MDRPayloadDecoder.decode(Data([0xE7, 0x01, 0x01])) == .dseeExtreme(true))
        #expect(try MDRPayloadDecoder.decode(Data([0xE9, 0x01, 0x00])) == .dseeExtreme(false))

        // Table 2 (0x0E) Multipoint & Connected Devices verified on live WH-1000XM6 (v3.1.5)
        #expect(OutgoingCommand.getMultipoint.dataType == .dataMdrNo2)
        #expect(OutgoingCommand.getMultipoint.encodePayload() == Data([0x36, 0x01]))
        #expect(OutgoingCommand.setMultipoint(false).dataType == .dataMdrNo2)
        #expect(OutgoingCommand.setMultipoint(false).encodePayload() == Data([0x38, 0x01, 0x00]))
        #expect(try MDRPayloadDecoder.decodeTable2(Data([0x37, 0x01, 0x01])) == .multipoint(true))
        #expect(try MDRPayloadDecoder.decodeTable2(Data([0x39, 0x01, 0x00])) == .multipoint(false))

        #expect(OutgoingCommand.getConnectedDevices.dataType == .dataMdrNo2)
        #expect(OutgoingCommand.getConnectedDevices.encodePayload() == Data([0x36, 0x00]))
        var devicesPayload = Data([0x37, 0x00, 0x02])
        devicesPayload.append(Data("AA:BB:CC:DD:EE:01".utf8))
        devicesPayload.append(contentsOf: [0x01, 0x06])
        devicesPayload.append(Data("Laptop".utf8))
        devicesPayload.append(Data("AA:BB:CC:DD:EE:02".utf8))
        devicesPayload.append(contentsOf: [0x02, 0x05])
        devicesPayload.append(Data("Phone".utf8))
        #expect(try MDRPayloadDecoder.decodeTable2(devicesPayload) == .connectedDevices(["Laptop", "Phone"]))
    }

    @Test("Noise Control encode and decode for XM6 (0x19) and legacy V2 (0x17) plus malformed rejection")
    func noiseControlCodec() throws {
        // XM6 (0x19) encode
        #expect(OutgoingCommand.getNoiseControl(format: .xm6).encodePayload() == Data([0x66, 0x19]))
        #expect(
            OutgoingCommand.setNoiseControl(.noiseCanceling, format: .xm6).encodePayload()
                == Data([0x68, 0x19, 0x01, 0x01, 0x00, 0x00, 0x0F, 0x00, 0x00])
        )
        #expect(
            OutgoingCommand.setNoiseControl(.ambientSound(level: 14, focusOnVoice: true, autoAmbient: true), format: .xm6)
                .encodePayload()
                == Data([0x68, 0x19, 0x01, 0x01, 0x01, 0x01, 14, 0x01, 0x00])
        )
        #expect(
            OutgoingCommand.setNoiseControl(.off, format: .xm6).encodePayload()
                == Data([0x68, 0x19, 0x01, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00])
        )

        // XM6 (0x19) decode
        #expect(
            try MDRPayloadDecoder.decode(Data([0x69, 0x19, 0x01, 0x01, 0x00, 0x00, 0x0F, 0x00, 0x00]))
                == .noiseControl(.noiseCanceling, format: .xm6, ambient: .fallback)
        )
        #expect(
            try MDRPayloadDecoder.decode(Data([0x69, 0x19, 0x01, 0x01, 0x01, 0x01, 0x0F, 0x01, 0x00]))
                == .noiseControl(.ambientSound(level: 15, focusOnVoice: true, autoAmbient: true), format: .xm6)
        )
        #expect(
            try MDRPayloadDecoder.decode(Data([0x67, 0x19, 0x01, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00]))
                == .noiseControl(.off, format: .xm6, ambient: .fallback)
        )

        // Legacy V2 (0x17) encode & decode
        #expect(OutgoingCommand.getNoiseControl(format: .legacyV2).encodePayload() == Data([0x66, 0x17]))
        #expect(
            OutgoingCommand.setNoiseControl(.noiseCanceling, format: .legacyV2).encodePayload()
                == Data([0x68, 0x17, 0x01, 0x01, 0x00, 0x00, 0x00])
        )
        #expect(
            OutgoingCommand.setNoiseControl(.ambientSound(level: 12, focusOnVoice: true, autoAmbient: true), format: .legacyV2)
                .encodePayload()
                == Data([0x68, 0x17, 0x01, 0x01, 0x01, 0x01, 12])
        )
        #expect(
            OutgoingCommand.setNoiseControl(.off, format: .legacyV2).encodePayload()
                == Data([0x68, 0x17, 0x01, 0x00, 0x00, 0x00, 0x00])
        )
        #expect(
            try MDRPayloadDecoder.decode(Data([0x67, 0x17, 0x01, 0x01, 0x01, 0x01, 12]))
                == .noiseControl(.ambientSound(level: 12, focusOnVoice: true, autoAmbient: false), format: .legacyV2)
        )
        #expect(
            try MDRPayloadDecoder.decode(Data([0x69, 0x17, 0x01, 0x00, 0x00, 0x00, 0x00]))
                == .noiseControl(.off, format: .legacyV2)
        )

        // Malformed NC/ASM payloads rejected
        #expect {
            _ = try MDRPayloadDecoder.decode(Data([0x67, 0x19, 0x01, 0x01]))
        } throws: { error in
            if case .malformedPayload(let command, _) = error as? ProtocolError {
                return command == 0x67
            }
            return false
        }
        #expect {
            _ = try MDRPayloadDecoder.decode(Data([0x69, 0x19, 0x01, 0x01, 0x01, 0x00]))
        } throws: { error in
            if case .malformedPayload(let command, _) = error as? ProtocolError {
                return command == 0x69
            }
            return false
        }
    }

    @Test("10-band Equalizer encode and decode preserves unknown presets")
    func equalizerCodec() throws {
        let gains = [-6, -3, 0, 2, 4, 6, 3, 1, -2, -5]
        let payload = OutgoingCommand.setEqualizerCustom(preset: .custom1, bands: gains).encodePayload()
        #expect(payload.prefix(4) == Data([0x58, 0x00, 0xA1, 10]))
        #expect(Array(payload.dropFirst(4)) == [0, 3, 6, 8, 10, 12, 9, 7, 4, 1])

        var response = Data([0x57, 0x00, 0xA1, 10])
        response.append(contentsOf: [0, 3, 6, 8, 10, 12, 9, 7, 4, 1])
        #expect(try MDRPayloadDecoder.decode(response) == .equalizer(EqualizerState(preset: .custom1, bands: gains)))

        // Unknown preset 0x7F preserved on encode and decode
        #expect(OutgoingCommand.setEqualizerPreset(.unknown(0x7F)).encodePayload() == Data([0x58, 0x00, 0x7F, 0x00]))
        var unknownResponse = Data([0x59, 0x00, 0x7F, 10])
        unknownResponse.append(contentsOf: Array(repeating: UInt8(6), count: 10))
        #expect(
            try MDRPayloadDecoder.decode(unknownResponse)
                == .equalizer(EqualizerState(preset: .unknown(0x7F), bands: Array(repeating: 0, count: 10)))
        )
    }

    @Test("EQ report without all 10 bands leaves the bands unknown", arguments: [[0], [10, 6, 6], [6, 6, 6, 6, 6, 6, 6]])
    func incompleteBandsAreUnknown(tail: [Int]) throws {
        let payload = Data([0x57, 0x00, 0xA1] + tail.map { UInt8($0) })
        guard case .equalizer(let eq) = try MDRPayloadDecoder.decode(payload) else {
            Issue.record("Expected an equalizer event")
            return
        }
        #expect(eq.preset == .custom1)
        #expect(eq.bands == nil)
    }

    @Test(
        "Out-of-range boolean and battery bytes are rejected",
        arguments: [
            [0x23, 0x00, 101, 0x00], [0xE7, 0x01, 0x02], [0xF7, 0x0C, 0x02, 0x01], [0xF7, 0x01, 0xFF],
            [0x69, 0x19, 0x01, 0x02, 0x00], [0x69, 0x19, 0x01, 0x01, 0x01, 0x02, 0x0A, 0x00, 0x00],
        ])
    func invalidValuesAreRejected(bytes: [Int]) {
        #expect(throws: ProtocolError.self) {
            _ = try MDRPayloadDecoder.decode(Data(bytes.map { UInt8($0) }))
        }
    }

    @Test("Invalid multipoint byte and truncated connected-device list are rejected")
    func invalidTable2PayloadsAreRejected() {
        #expect(throws: ProtocolError.self) {
            _ = try MDRPayloadDecoder.decodeTable2(Data([0x37, 0x01, 0x02]))
        }
        var truncated = Data([0x37, 0x00, 0x02])
        truncated.append(Data("AA:BB:CC:DD:EE:01".utf8))
        truncated.append(contentsOf: [0x01, 0x06])
        truncated.append(Data("Laptop".utf8))
        #expect(throws: ProtocolError.self) {
            _ = try MDRPayloadDecoder.decodeTable2(truncated)
        }
    }

    @Test("Connected devices are unknown until reported")
    func connectedDevicesStartUnknown() {
        #expect(HeadsetState().smartFeatures.connectedDevices == nil)
    }
}
