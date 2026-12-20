import Foundation

/// Pure decoder for Sony MDR V2 Table 1 (`0x0C`) and Table 2 (`0x0E`) payloads.
public enum MDRPayloadDecoder {
    public static func decode(_ payload: Data) throws -> IncomingEvent {
        guard let rawCmd = payload.first else {
            throw ProtocolError.malformedPayload(command: 0x00, detail: "Empty payload")
        }

        let bytes = Array(payload)
        guard let cmd = MDRCommandID(rawValue: rawCmd) else {
            return .unhandled(command: rawCmd, payload: payload)
        }

        switch cmd {
        case .connectRetProtocolInfo:
            return try decodeProtocolInfo(bytes, rawCmd: rawCmd)
        case .connectRetDeviceInfo:
            return try decodeDeviceInfo(bytes, rawCmd: rawCmd, payload: payload)
        case .connectRetSupportFunction:
            return .supportFunctions(Data(bytes.dropFirst(2)))
        case .commonRetStatus, .commonNtfyStatus:
            return try decodeCommonStatus(bytes, rawCmd: rawCmd, payload: payload)
        case .powerRetParam, .powerNtfyParam:
            return try decodePower(bytes, rawCmd: rawCmd, payload: payload)
        case .ncAsmRetParam, .ncAsmNtfyParam:
            return try decodeNoiseControl(bytes, rawCmd: rawCmd, payload: payload)
        case .eqRetParam, .eqNtfyParam:
            return try decodeEqualizer(bytes, rawCmd: rawCmd)
        case .audioRetParam, .audioNtfyParam:
            return try decodeAudio(bytes, rawCmd: rawCmd, payload: payload)
        case .systemRetParam, .systemNtfyParam:
            return try decodeSystem(bytes, rawCmd: rawCmd, payload: payload)
        default:
            return .unhandled(command: rawCmd, payload: payload)
        }
    }

    private static func decodeProtocolInfo(_ bytes: [UInt8], rawCmd: UInt8) throws -> IncomingEvent {
        guard bytes.count >= 6 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Protocol info too short")
        }
        let version =
            (UInt32(bytes[2]) << 24)
            | (UInt32(bytes[3]) << 16)
            | (UInt32(bytes[4]) << 8)
            | UInt32(bytes[5])
        return .protocolInfo(version: version)
    }

    private static func decodeDeviceInfo(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Device info too short")
        }
        let strLen = Int(bytes[2])
        let strEnd = min(3 + strLen, bytes.count)
        let str = String(bytes: bytes[3..<strEnd], encoding: .utf8) ?? ""
        switch bytes[1] {
        case MDRInquiredType.deviceInfoModelName:
            return .deviceModelName(str)
        case MDRInquiredType.deviceInfoFirmwareVersion:
            return .firmwareVersion(str)
        default:
            return .unhandled(command: rawCmd, payload: payload)
        }
    }

    private static func decodeCommonStatus(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Common status payload too short")
        }
        if bytes[1] == MDRInquiredType.commonAudioCodec {
            return .audioCodec(AudioCodec(wireByte: bytes[2]))
        }
        return .unhandled(command: rawCmd, payload: payload)
    }

    private static func decodePower(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Power payload too short")
        }
        switch bytes[1] {
        case MDRInquiredType.powerBattery:
            guard bytes.count >= 4 else {
                throw ProtocolError.malformedPayload(command: rawCmd, detail: "Battery payload < 4 bytes")
            }
            return .battery(BatteryStatus(level: Int(bytes[2]), isCharging: bytes[3] != 0x00))
        case MDRInquiredType.powerAutoPowerOff:
            return .autoPowerOff(AutoPowerOffMode(wireByte: bytes[2]))
        default:
            return .unhandled(command: rawCmd, payload: payload)
        }
    }

    private static func decodeNoiseControl(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 5 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "NCASM payload too short")
        }
        guard let format = NCASMFormat(rawValue: bytes[1]) else {
            return .unhandled(command: rawCmd, payload: payload)
        }
        guard bytes[3] != 0x00 else {
            return .noiseControl(.off, format: format)
        }
        guard bytes[4] == 0x01 else {
            return .noiseControl(.noiseCanceling, format: format)
        }
        guard bytes.count >= 7 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Ambient payload missing voice/level bytes")
        }
        let focusOnVoice = bytes[5] != 0x00
        let level = Int(bytes[6])
        let autoAmbient = (format == .xm6 && bytes.count >= 8) ? (bytes[7] != 0x00) : false
        return .noiseControl(
            .ambientSound(
                level: NoiseControlMode.clampedAmbientLevel(level),
                focusOnVoice: focusOnVoice,
                autoAmbient: autoAmbient
            ),
            format: format
        )
    }

    private static func decodeEqualizer(_ bytes: [UInt8], rawCmd: UInt8) throws -> IncomingEvent {
        guard bytes.count >= 4 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "EQ payload too short")
        }
        let preset = EQPreset(wireByte: bytes[2])
        let available = min(Int(bytes[3]), bytes.count - 4)
        let rawBands = available > 0 ? Array(bytes[4..<(4 + available)]) : []
        let bands =
            rawBands.isEmpty
            ? Array(repeating: 0, count: EqualizerState.bandCount)
            : EqualizerState.fromWireBands(rawBands)
        return .equalizer(EqualizerState(preset: preset, bands: bands))
    }

    private static func decodeAudio(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Audio payload too short")
        }
        if bytes[1] == MDRInquiredType.audioUpscalingDSEE {
            return .dseeExtreme(bytes[2] != 0x00)
        }
        return .unhandled(command: rawCmd, payload: payload)
    }

    private static func decodeSystem(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "System payload too short")
        }
        let enabled = bytes[2] != 0x00
        switch bytes[1] {
        case MDRInquiredType.systemSpeakToChat:
            return .speakToChat(enabled)
        case MDRInquiredType.systemPauseWhenRemoved:
            return .pauseWhenRemoved(enabled)
        default:
            return .unhandled(command: rawCmd, payload: payload)
        }
    }

    /// Pure decoder for Sony MDR V2 Table 2 (`dataMdrNo2` = `0x0E`) payloads (Multipoint & Connected Devices).
    public static func decodeTable2(_ payload: Data) throws -> IncomingEvent {
        guard let rawCmd = payload.first else {
            throw ProtocolError.malformedPayload(command: 0x00, detail: "Empty Table 2 payload")
        }
        let bytes = Array(payload)
        guard rawCmd == MDRInquiredType.table2PairingRetParam || rawCmd == MDRInquiredType.table2PairingNtfyParam else {
            return .unhandled(command: rawCmd, payload: payload)
        }
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Table 2 pairing payload too short")
        }

        switch bytes[1] {
        case MDRInquiredType.table2Multipoint:
            return .multipoint(bytes[2] != 0x00)
        case MDRInquiredType.table2ConnectedDevices:
            return .connectedDevices(parseConnectedDeviceNames(bytes))
        default:
            return .unhandled(command: rawCmd, payload: payload)
        }
    }

    /// Parses `[0x37/0x39, 0x00, count, (17B MAC, 1B status, 1B nameLen, nameBytes)...]`
    private static func parseConnectedDeviceNames(_ bytes: [UInt8]) -> [String] {
        guard bytes.count >= 3 else { return [] }
        let count = Int(bytes[2])
        var names: [String] = []
        var offset = 3
        for _ in 0..<count {
            // 17-byte ASCII MAC address ("XX:XX:XX:XX:XX:XX") + 1-byte connection flag + 1-byte name length
            guard offset + 19 <= bytes.count else { break }
            let nameLen = Int(bytes[offset + 18])
            let nameStart = offset + 19
            let nameEnd = nameStart + nameLen
            guard nameEnd <= bytes.count else { break }
            if let name = String(bytes: bytes[nameStart..<nameEnd], encoding: .utf8), !name.isEmpty {
                names.append(name)
            }
            offset = nameEnd
        }
        return names
    }
}
