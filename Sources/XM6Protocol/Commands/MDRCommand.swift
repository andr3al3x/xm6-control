import Foundation

/// Sony MDR V2 Table 1 (`dataMdr` = 0x0C) command opcodes.
public enum MDRCommandID: UInt8, Sendable {
    // Connection & Handshake
    case connectGetProtocolInfo = 0x00
    case connectRetProtocolInfo = 0x01
    case connectGetDeviceInfo = 0x04
    case connectRetDeviceInfo = 0x05
    case connectGetSupportFunction = 0x06
    case connectRetSupportFunction = 0x07

    // Common Status (Audio Codec, Upscaling Effect)
    case commonGetStatus = 0x12
    case commonRetStatus = 0x13
    case commonNtfyStatus = 0x15

    // Power & Battery (V2)
    case powerGetParam = 0x22
    case powerRetParam = 0x23
    case powerNtfyParam = 0x24
    case powerSetParam = 0x28

    // Equalizer (EQEBB)
    case eqGetParam = 0x56
    case eqRetParam = 0x57
    case eqSetParam = 0x58
    case eqNtfyParam = 0x59

    // Noise Canceling / Ambient Sound (NCASM)
    case ncAsmGetParam = 0x66
    case ncAsmRetParam = 0x67
    case ncAsmSetParam = 0x68
    case ncAsmNtfyParam = 0x69

    // Audio / Upscaling (DSEE Extreme)
    case audioGetParam = 0xE6
    case audioRetParam = 0xE7
    case audioSetParam = 0xE8
    case audioNtfyParam = 0xE9

    // System (Speak-to-Chat, Multipoint, Wearing Detection, Auto Power Off)
    case systemGetParam = 0xF6
    case systemRetParam = 0xF7
    case systemSetParam = 0xF8
    case systemNtfyParam = 0xF9
}

/// Sub-type constants for Sony MDR V2 subsystems.
public enum MDRInquiredType {
    // CONNECT_GET_DEVICE_INFO
    public static let deviceInfoModelName: UInt8 = 0x01
    public static let deviceInfoFirmwareVersion: UInt8 = 0x02

    // COMMON_STATUS (0x12/0x13/0x15)
    public static let commonAudioCodec: UInt8 = 0x02

    // POWER (0x22/0x23/0x24/0x28)
    public static let powerBattery: UInt8 = 0x00
    public static let powerAutoPowerOff: UInt8 = 0x05
    public static let powerOff: UInt8 = 0x01

    // EQEBB (0x56..0x59)
    public static let eqPresetAndBands: UInt8 = 0x00

    // NCASM (0x66..0x69)
    /// Seamless NC/ASM V2 with Auto Ambient Sound (WH-1000XM6).
    public static let ncAsmModeXM6: UInt8 = 0x19
    /// Legacy V2 NC/ASM (WH-1000XM4 / ULT WEAR).
    public static let ncAsmModeV2Legacy: UInt8 = 0x17

    // AUDIO (0xE6..0xE9)
    public static let audioUpscalingDSEE: UInt8 = 0x01

    // SYSTEM (0xF6..0xF9)
    public static let systemSpeakToChat: UInt8 = 0x05
    public static let systemPauseWhenRemoved: UInt8 = 0x06
    public static let systemMultipoint: UInt8 = 0x0B
}

/// Outgoing commands that can be sent to the WH-1000XM6.
public enum OutgoingCommand: Equatable, Sendable {
    // Handshake / Queries
    case getProtocolInfo
    case getDeviceModelName
    case getFirmwareVersion
    case getSupportFunctions
    case getAudioCodec
    case getBattery
    case getNoiseControl(inquiredType: UInt8 = MDRInquiredType.ncAsmModeXM6)
    case getEqualizer
    case getDSEE
    case getSpeakToChat
    case getMultipoint
    case getPauseWhenRemoved
    case getAutoPowerOff

    // Mutations
    case setNoiseControl(NoiseControlMode, inquiredType: UInt8 = MDRInquiredType.ncAsmModeXM6)
    case setEqualizerPreset(EQPreset)
    case setEqualizerCustom(preset: EQPreset, bands: [Int])
    case setDSEE(Bool)
    case setSpeakToChat(Bool)
    case setMultipoint(Bool)
    case setPauseWhenRemoved(Bool)
    case setAutoPowerOff(AutoPowerOffMode)
    case powerOff

    /// Encodes the command into a Table 1 (`dataMdr`) payload.
    public func encodePayload() -> Data {
        if let queryPayload = encodeQueryPayload() {
            return queryPayload
        }
        return encodeMutationPayload()
    }

    private func encodeQueryPayload() -> Data? {
        switch self {
        case .getProtocolInfo:
            return Data([MDRCommandID.connectGetProtocolInfo.rawValue, 0x00])
        case .getDeviceModelName:
            return Data([MDRCommandID.connectGetDeviceInfo.rawValue, MDRInquiredType.deviceInfoModelName])
        case .getFirmwareVersion:
            return Data([MDRCommandID.connectGetDeviceInfo.rawValue, MDRInquiredType.deviceInfoFirmwareVersion])
        case .getSupportFunctions:
            return Data([MDRCommandID.connectGetSupportFunction.rawValue, 0x00])
        case .getAudioCodec:
            return Data([MDRCommandID.commonGetStatus.rawValue, MDRInquiredType.commonAudioCodec])
        case .getBattery:
            return Data([MDRCommandID.powerGetParam.rawValue, MDRInquiredType.powerBattery])
        case .getNoiseControl(let inquiredType):
            return Data([MDRCommandID.ncAsmGetParam.rawValue, inquiredType])
        case .getEqualizer:
            return Data([MDRCommandID.eqGetParam.rawValue, MDRInquiredType.eqPresetAndBands])
        case .getDSEE:
            return Data([MDRCommandID.audioGetParam.rawValue, MDRInquiredType.audioUpscalingDSEE])
        case .getSpeakToChat:
            return Data([MDRCommandID.systemGetParam.rawValue, MDRInquiredType.systemSpeakToChat])
        case .getMultipoint:
            return Data([MDRCommandID.systemGetParam.rawValue, MDRInquiredType.systemMultipoint])
        case .getPauseWhenRemoved:
            return Data([MDRCommandID.systemGetParam.rawValue, MDRInquiredType.systemPauseWhenRemoved])
        case .getAutoPowerOff:
            return Data([MDRCommandID.powerGetParam.rawValue, MDRInquiredType.powerAutoPowerOff])
        default:
            return nil
        }
    }

    private func encodeMutationPayload() -> Data {
        switch self {
        case .setNoiseControl(let mode, let inquiredType):
            return Self.encodeNoiseControl(mode, inquiredType: inquiredType)

        case .setEqualizerPreset(let preset):
            return Data([
                MDRCommandID.eqSetParam.rawValue,
                MDRInquiredType.eqPresetAndBands,
                preset.rawValue,
                0x00,
            ])

        case .setEqualizerCustom(let preset, let bands):
            let eq = EqualizerState(preset: preset, bands: bands)
            let wireBands = eq.wireBands
            var payload = Data([
                MDRCommandID.eqSetParam.rawValue,
                MDRInquiredType.eqPresetAndBands,
                preset.rawValue,
                UInt8(wireBands.count),
            ])
            payload.append(contentsOf: wireBands)
            return payload

        case .setDSEE(let enabled):
            return Data([MDRCommandID.audioSetParam.rawValue, MDRInquiredType.audioUpscalingDSEE, enabled ? 0x01 : 0x00])

        case .setSpeakToChat(let enabled):
            return Data([MDRCommandID.systemSetParam.rawValue, MDRInquiredType.systemSpeakToChat, enabled ? 0x01 : 0x00])

        case .setMultipoint(let enabled):
            return Data([MDRCommandID.systemSetParam.rawValue, MDRInquiredType.systemMultipoint, enabled ? 0x01 : 0x00])

        case .setPauseWhenRemoved(let enabled):
            return Data([MDRCommandID.systemSetParam.rawValue, MDRInquiredType.systemPauseWhenRemoved, enabled ? 0x01 : 0x00])

        case .setAutoPowerOff(let mode):
            return Data([MDRCommandID.powerSetParam.rawValue, MDRInquiredType.powerAutoPowerOff, mode.rawValue])

        case .powerOff:
            return Data([MDRCommandID.powerSetParam.rawValue, MDRInquiredType.powerOff, 0x01])

        default:
            return Data()
        }
    }

    private static func encodeNoiseControl(_ mode: NoiseControlMode, inquiredType: UInt8) -> Data {
        // WH-1000XM6 (`0x19`): 9-byte payload:
        // [0x68, 0x19, valueChange(0x01), totalEffect(0/1), mode(0=ANC,1=ASM), voice(0/1), level(1..20), auto(0/1), sens(0)]
        // Legacy V2 (`0x17`): 7-byte payload.
        guard inquiredType == MDRInquiredType.ncAsmModeXM6 else {
            return encodeLegacyNoiseControl(mode, inquiredType: inquiredType)
        }
        switch mode {
        case .noiseCanceling:
            return Data([MDRCommandID.ncAsmSetParam.rawValue, inquiredType, 0x01, 0x01, 0x00, 0x00, 0x0F, 0x00, 0x00])
        case .ambientSound(let level, let focusOnVoice, let autoAmbient):
            let clamped = UInt8(NoiseControlMode.clampedAmbientLevel(level))
            let voiceByte: UInt8 = focusOnVoice ? 0x01 : 0x00
            let autoByte: UInt8 = autoAmbient ? 0x01 : 0x00
            return Data([MDRCommandID.ncAsmSetParam.rawValue, inquiredType, 0x01, 0x01, 0x01, voiceByte, clamped, autoByte, 0x00])
        case .off:
            return Data([MDRCommandID.ncAsmSetParam.rawValue, inquiredType, 0x01, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00])
        }
    }

    private static func encodeLegacyNoiseControl(_ mode: NoiseControlMode, inquiredType: UInt8) -> Data {
        switch mode {
        case .noiseCanceling:
            return Data([MDRCommandID.ncAsmSetParam.rawValue, inquiredType, 0x01, 0x01, 0x00, 0x00, 0x00])
        case .ambientSound(let level, let focusOnVoice, _):
            let clamped = UInt8(NoiseControlMode.clampedAmbientLevel(level))
            return Data([
                MDRCommandID.ncAsmSetParam.rawValue, inquiredType, 0x01, 0x01, 0x01, focusOnVoice ? 0x01 : 0x00, clamped,
            ])
        case .off:
            return Data([MDRCommandID.ncAsmSetParam.rawValue, inquiredType, 0x01, 0x00, 0x00, 0x00, 0x00])
        }
    }

    public var commandByte: UInt8 {
        encodePayload().first ?? 0x00
    }
}

/// Decoded incoming protocol event from the headset.
public enum IncomingEvent: Equatable, Sendable {
    case protocolInfo(version: UInt32)
    case deviceModelName(String)
    case firmwareVersion(String)
    case supportFunctions(Data)
    case audioCodec(AudioCodec)
    case battery(BatteryStatus)
    case noiseControl(NoiseControlMode, inquiredType: UInt8)
    case equalizer(EqualizerState)
    case dseeExtreme(Bool)
    case speakToChat(Bool)
    case multipoint(Bool)
    case pauseWhenRemoved(Bool)
    case autoPowerOff(AutoPowerOffMode)
    case unhandled(command: UInt8, payload: Data)
}

/// Pure decoder for Sony MDR V2 Table 1 payloads.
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
            return .autoPowerOff(AutoPowerOffMode(rawValue: bytes[2]) ?? .offWhenRemoved)
        default:
            return .unhandled(command: rawCmd, payload: payload)
        }
    }

    private static func decodeNoiseControl(_ bytes: [UInt8], rawCmd: UInt8, payload: Data) throws -> IncomingEvent {
        guard bytes.count >= 5 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "NCASM payload too short")
        }
        let inquired = bytes[1]
        guard inquired == MDRInquiredType.ncAsmModeXM6 || inquired == MDRInquiredType.ncAsmModeV2Legacy else {
            return .unhandled(command: rawCmd, payload: payload)
        }
        guard bytes[3] != 0x00 else {
            return .noiseControl(.off, inquiredType: inquired)
        }
        guard bytes[4] == 0x01 else {
            return .noiseControl(.noiseCanceling, inquiredType: inquired)
        }
        let focusOnVoice = bytes.count >= 6 ? (bytes[5] != 0x00) : false
        let level = bytes.count >= 7 ? Int(bytes[6]) : 15
        let autoAmbient = (inquired == MDRInquiredType.ncAsmModeXM6 && bytes.count >= 8) ? (bytes[7] != 0x00) : false
        return .noiseControl(
            .ambientSound(
                level: NoiseControlMode.clampedAmbientLevel(level),
                focusOnVoice: focusOnVoice,
                autoAmbient: autoAmbient
            ),
            inquiredType: inquired
        )
    }

    private static func decodeEqualizer(_ bytes: [UInt8], rawCmd: UInt8) throws -> IncomingEvent {
        guard bytes.count >= 4 else {
            throw ProtocolError.malformedPayload(command: rawCmd, detail: "EQ payload too short")
        }
        let preset = EQPreset(rawValue: bytes[2]) ?? .manual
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
        case MDRInquiredType.systemMultipoint:
            return .multipoint(enabled)
        default:
            return .unhandled(command: rawCmd, payload: payload)
        }
    }
}
