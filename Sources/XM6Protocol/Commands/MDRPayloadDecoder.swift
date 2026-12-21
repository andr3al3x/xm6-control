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
        case .powerRetStatus, .powerNtfyStatus:
            return try decodePowerStatus(bytes, rawCmd: rawCmd, payload: payload)
        case .powerRetParam, .powerNtfyParam:
            return try decodePowerParam(bytes, rawCmd: rawCmd, payload: payload)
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

    private static func decodePowerStatus(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Power status payload too short")
        }
        guard bytes[1] == MDRInquiredType.powerBattery else {
            return .unhandled(command: rawCmd, payload: payload)
        }
        guard bytes.count >= 4 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Battery payload < 4 bytes")
        }
        guard bytes[2] <= 100 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Battery level above 100")
        }
        return .battery(BatteryStatus(level: Int(bytes[2]), isCharging: boolean(bytes[3])))
    }

    private static func decodePowerParam(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Power parameter payload too short")
        }
        guard bytes[1] == MDRInquiredType.powerAutoPowerOff else {
            return .unhandled(command: rawCmd, payload: payload)
        }
        return .autoPowerOff(AutoPowerOffMode(wireByte: bytes[2]))
    }

    private static func decodeNoiseControl(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 5 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "NCASM payload too short")
        }
        guard let format = NCASMFormat(rawValue: bytes[1]) else {
            return .unhandled(command: rawCmd, payload: payload)
        }
        let isOn = try requireBoolean(bytes[3], rawCmd: rawCmd)
        let settings = decodeAmbientSettings(bytes, format: format)
        let isLevelInRange =
            bytes.count >= 7
            && (NoiseControlMode.minAmbientLevel...NoiseControlMode.maxAmbientLevel).contains(Int(bytes[6]))
        let retained = isLevelInRange ? settings : nil
        guard isOn else {
            return .noiseControl(.off, format: format, ambient: retained)
        }
        switch bytes[4] {
        case 0x00: return .noiseControl(.noiseCanceling, format: format, ambient: retained)
        case 0x01: break
        default: return .noiseControl(nil, format: format, ambient: retained)
        }
        guard let settings else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Ambient voice/level bytes missing or invalid")
        }
        return .noiseControl(
            .ambientSound(level: settings.level, focusOnVoice: settings.focusOnVoice, autoAmbient: settings.autoAmbient),
            format: format
        )
    }

    private static func decodeAmbientSettings(_ bytes: [UInt8], format: NCASMFormat) -> AmbientSettings? {
        guard bytes.count >= 7, let focusOnVoice = boolean(bytes[5]) else { return nil }
        let hasAuto = format == .xm6 && bytes.count >= 8
        guard let autoAmbient = hasAuto ? boolean(bytes[7]) : false else { return nil }
        return AmbientSettings(level: Int(bytes[6]), focusOnVoice: focusOnVoice, autoAmbient: autoAmbient)
    }

    private static func boolean(_ byte: UInt8) -> Bool? {
        switch byte {
        case 0x00: return false
        case 0x01: return true
        default: return nil
        }
    }

    private static func requireBoolean(_ byte: UInt8, rawCmd: UInt8) throws -> Bool {
        guard let value = boolean(byte) else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: String(format: "Invalid boolean 0x%02X", byte))
        }
        return value
    }

    private static func decodeEqualizer(_ bytes: [UInt8], rawCmd: UInt8) throws -> IncomingEvent {
        guard bytes.count >= 4 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "EQ payload too short")
        }
        let preset = EQPreset(wireByte: bytes[2])
        let end = 4 + Int(bytes[3])
        let bands = bytes.count >= end ? EqualizerState.fromWireBands(Array(bytes[4..<end])) : nil
        return .equalizer(EqualizerState(preset: preset, bands: bands))
    }

    private static func decodeAudio(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "Audio payload too short")
        }
        if bytes[1] == MDRInquiredType.audioUpscalingDSEE {
            return .dseeExtreme(try requireBoolean(bytes[2], rawCmd: rawCmd))
        }
        return .unhandled(command: rawCmd, payload: payload)
    }

    private static func decodeSystem(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 3 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "System payload too short")
        }
        switch bytes[1] {
        case MDRInquiredType.systemSpeakToChat:
            return .speakToChat(try !requireBoolean(bytes[2], rawCmd: rawCmd))
        case MDRInquiredType.systemPauseWhenRemoved:
            return .pauseWhenRemoved(try !requireBoolean(bytes[2], rawCmd: rawCmd))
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
            return .multipoint(try requireBoolean(bytes[2], rawCmd: rawCmd))
        case MDRInquiredType.table2ConnectedDevices:
            return .connectedDevices(try parseConnectedDeviceNames(bytes, rawCmd: rawCmd))
        default:
            return .unhandled(command: rawCmd, payload: payload)
        }
    }

    /// Parses `[0x37/0x39, 0x00, count, (17B MAC, 1B status, 1B nameLen, nameBytes)...]`
    private static func parseConnectedDeviceNames(_ bytes: [UInt8], rawCmd: UInt8) throws -> [String] {
        let truncated = ProtocolError.malformedPayload(command: rawCmd, detail: "Connected devices list truncated")
        let count = Int(bytes[2])
        var names: [String] = []
        var offset = 3
        for _ in 0..<count {
            // 17-byte ASCII MAC address ("XX:XX:XX:XX:XX:XX") + 1-byte connection flag + 1-byte name length
            guard offset + 19 <= bytes.count else { throw truncated }
            let nameLen = Int(bytes[offset + 18])
            let nameStart = offset + 19
            let nameEnd = nameStart + nameLen
            guard nameEnd <= bytes.count else { throw truncated }
            if let name = String(bytes: bytes[nameStart..<nameEnd], encoding: .utf8), !name.isEmpty {
                names.append(name)
            }
            offset = nameEnd
        }
        return names
    }
}
