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
    case powerGetStatus = 0x22
    case powerRetStatus = 0x23
    case powerNtfyStatus = 0x25
    case powerGetParam = 0x26
    case powerRetParam = 0x27
    case powerSetParam = 0x28
    case powerNtfyParam = 0x29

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

    // System (Speak-to-Chat, Wearing Detection)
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

    // POWER (status 0x22/0x23/0x25, parameters 0x26..0x29)
    public static let powerBattery: UInt8 = 0x00
    public static let powerAutoPowerOff: UInt8 = 0x05

    // EQEBB (0x56..0x59)
    public static let eqPresetAndBands: UInt8 = 0x00

    // AUDIO (0xE6..0xE9)
    public static let audioUpscalingDSEE: UInt8 = 0x01

    // SYSTEM (0xF6..0xF9)
    public static let systemSpeakToChat: UInt8 = 0x0C
    public static let systemPauseWhenRemoved: UInt8 = 0x01

    // TABLE 2 (0x0E) PAIRING / MULTIPOINT (0x36..0x39)
    public static let table2PairingGetParam: UInt8 = 0x36
    public static let table2PairingRetParam: UInt8 = 0x37
    public static let table2PairingSetParam: UInt8 = 0x38
    public static let table2PairingNtfyParam: UInt8 = 0x39
    public static let table2ConnectedDevices: UInt8 = 0x00
    public static let table2Multipoint: UInt8 = 0x01
}

/// Outgoing commands that can be sent to a Sony MDR V2 headset.
public enum OutgoingCommand: Equatable, Sendable {
    // Handshake / Queries
    case getProtocolInfo
    case getDeviceModelName
    case getFirmwareVersion
    case getSupportFunctions
    case getAudioCodec
    case getBattery
    case getNoiseControl(format: NCASMFormat = .xm6)
    case getEqualizer
    case getDSEE
    case getSpeakToChat
    case getMultipoint
    case getConnectedDevices
    case getPauseWhenRemoved
    case getAutoPowerOff

    // Mutations
    case setNoiseControl(NoiseControlMode, format: NCASMFormat = .xm6)
    case setEqualizerPreset(EQPreset)
    case setEqualizerCustom(preset: EQPreset, bands: [Int])
    case setDSEE(Bool)
    case setSpeakToChat(Bool)
    case setMultipoint(Bool)
    case setPauseWhenRemoved(Bool)
    case setAutoPowerOff(AutoPowerOffMode)

    /// Coalescing key for continuous/idempotent mutations so rapid updates replace older queued entries.
    enum CoalesceKey: Equatable {
        case noiseControl
        case equalizerPreset
        case equalizerBands(EQPreset)
        case dsee
        case speakToChat
        case multipoint
        case pauseWhenRemoved
        case autoPowerOff
    }

    var coalesceKey: CoalesceKey? {
        switch self {
        case .setNoiseControl: return .noiseControl
        case .setEqualizerPreset: return .equalizerPreset
        case .setEqualizerCustom(let preset, _): return .equalizerBands(preset)
        case .setDSEE: return .dsee
        case .setSpeakToChat: return .speakToChat
        case .setMultipoint: return .multipoint
        case .setPauseWhenRemoved: return .pauseWhenRemoved
        case .setAutoPowerOff: return .autoPowerOff
        case .getProtocolInfo, .getDeviceModelName, .getFirmwareVersion, .getSupportFunctions,
            .getAudioCodec, .getBattery, .getNoiseControl, .getEqualizer, .getDSEE,
            .getSpeakToChat, .getMultipoint, .getConnectedDevices, .getPauseWhenRemoved, .getAutoPowerOff:
            return nil
        }
    }

    /// Frame data type: Table 2 (`dataMdrNo2` = `0x0E`) for Multipoint/Pairing, Table 1 (`dataMdr` = `0x0C`) otherwise.
    public var dataType: MDRDataType {
        switch self {
        case .getMultipoint, .getConnectedDevices, .setMultipoint:
            return .dataMdrNo2
        case .getProtocolInfo, .getDeviceModelName, .getFirmwareVersion, .getSupportFunctions,
            .getAudioCodec, .getBattery, .getNoiseControl, .getEqualizer, .getDSEE,
            .getSpeakToChat, .getPauseWhenRemoved, .getAutoPowerOff,
            .setNoiseControl, .setEqualizerPreset, .setEqualizerCustom, .setDSEE,
            .setSpeakToChat, .setPauseWhenRemoved, .setAutoPowerOff:
            return .dataMdr
        }
    }

    /// Exhaustive payload encoder — every new case is compiler-checked.
    /// `ambient` fills the ambient bytes of ANC/Off SETs so they don't reset the headset's settings.
    public func encodePayload(ambient: AmbientSettings? = nil) -> Data {
        switch self {
        case .getProtocolInfo, .getDeviceModelName, .getFirmwareVersion, .getSupportFunctions,
            .getAudioCodec, .getBattery, .getNoiseControl, .getEqualizer, .getDSEE,
            .getSpeakToChat, .getMultipoint, .getConnectedDevices, .getPauseWhenRemoved, .getAutoPowerOff:
            return encodeQueryPayload()
        case .setNoiseControl, .setEqualizerPreset, .setEqualizerCustom, .setDSEE,
            .setSpeakToChat, .setMultipoint, .setPauseWhenRemoved, .setAutoPowerOff:
            return encodeMutationPayload(ambient: ambient)
        }
    }

    private func encodeQueryPayload() -> Data {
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
            return Data([MDRCommandID.powerGetStatus.rawValue, MDRInquiredType.powerBattery])
        case .getNoiseControl(let format):
            return Data([MDRCommandID.ncAsmGetParam.rawValue, format.rawValue])
        case .getEqualizer:
            return Data([MDRCommandID.eqGetParam.rawValue, MDRInquiredType.eqPresetAndBands])
        case .getDSEE:
            return Data([MDRCommandID.audioGetParam.rawValue, MDRInquiredType.audioUpscalingDSEE])
        case .getSpeakToChat:
            return Data([MDRCommandID.systemGetParam.rawValue, MDRInquiredType.systemSpeakToChat])
        case .getMultipoint:
            return Data([MDRInquiredType.table2PairingGetParam, MDRInquiredType.table2Multipoint])
        case .getConnectedDevices:
            return Data([MDRInquiredType.table2PairingGetParam, MDRInquiredType.table2ConnectedDevices])
        case .getPauseWhenRemoved:
            return Data([MDRCommandID.systemGetParam.rawValue, MDRInquiredType.systemPauseWhenRemoved])
        case .getAutoPowerOff:
            return Data([MDRCommandID.powerGetParam.rawValue, MDRInquiredType.powerAutoPowerOff])
        case .setNoiseControl, .setEqualizerPreset, .setEqualizerCustom, .setDSEE,
            .setSpeakToChat, .setMultipoint, .setPauseWhenRemoved, .setAutoPowerOff:
            preconditionFailure("Mutation routed to encodeQueryPayload")
        }
    }

    private func encodeMutationPayload(ambient: AmbientSettings?) -> Data {
        switch self {
        case .setNoiseControl(let mode, let format):
            return Self.encodeNoiseControl(mode, format: format, ambient: ambient)
        case .setEqualizerPreset(let preset):
            return Data([MDRCommandID.eqSetParam.rawValue, MDRInquiredType.eqPresetAndBands, preset.wireByte, 0x00])
        case .setEqualizerCustom(let preset, let bands):
            return Self.encodeCustomEqualizer(preset: preset, bands: bands)
        case .setDSEE(let enabled):
            return Data([MDRCommandID.audioSetParam.rawValue, MDRInquiredType.audioUpscalingDSEE, enabled ? 0x01 : 0x00])
        case .setSpeakToChat(let enabled):
            return Data([
                MDRCommandID.systemSetParam.rawValue, MDRInquiredType.systemSpeakToChat,
                Self.invertedBoolean(enabled), 0x01,
            ])
        case .setMultipoint(let enabled):
            return Data([MDRInquiredType.table2PairingSetParam, MDRInquiredType.table2Multipoint, enabled ? 0x01 : 0x00])
        case .setPauseWhenRemoved(let enabled):
            return Data([
                MDRCommandID.systemSetParam.rawValue, MDRInquiredType.systemPauseWhenRemoved,
                Self.invertedBoolean(enabled),
            ])
        case .setAutoPowerOff(let mode):
            return Data([MDRCommandID.powerSetParam.rawValue, MDRInquiredType.powerAutoPowerOff, mode.wireByte, 0x00])
        case .getProtocolInfo, .getDeviceModelName, .getFirmwareVersion, .getSupportFunctions,
            .getAudioCodec, .getBattery, .getNoiseControl, .getEqualizer, .getDSEE,
            .getSpeakToChat, .getMultipoint, .getConnectedDevices, .getPauseWhenRemoved, .getAutoPowerOff:
            preconditionFailure("Query routed to encodeMutationPayload")
        }
    }

    /// Speak-to-Chat and pause when taken off report and take 00 for on.
    private static func invertedBoolean(_ enabled: Bool) -> UInt8 {
        enabled ? 0x00 : 0x01
    }

    private static func encodeCustomEqualizer(preset: EQPreset, bands: [Int]) -> Data {
        let wireBands = EqualizerState.normalizedBands(bands).map { UInt8($0 + EqualizerState.wireZeroOffset) }
        var payload = Data([
            MDRCommandID.eqSetParam.rawValue,
            MDRInquiredType.eqPresetAndBands,
            preset.wireByte,
            UInt8(wireBands.count),
        ])
        payload.append(contentsOf: wireBands)
        return payload
    }

    private static func encodeNoiseControl(
        _ mode: NoiseControlMode, format: NCASMFormat, ambient: AmbientSettings?
    ) -> Data {
        let isOn: UInt8 = mode.kind == .off ? 0x00 : 0x01
        let modeByte: UInt8 = mode.kind == .ambientSound ? 0x01 : 0x00
        var settings = ambient
        if case .ambientSound(let level, let focusOnVoice, let autoAmbient) = mode {
            settings = AmbientSettings(level: level, focusOnVoice: focusOnVoice, autoAmbient: autoAmbient)
        }
        var payload = Data([MDRCommandID.ncAsmSetParam.rawValue, format.rawValue, 0x01, isOn, modeByte])
        switch format {
        case .xm6:
            // WH-1000XM6 (`0x19`): 9-byte payload:
            // [0x68, 0x19, valueChange(0x01), totalEffect(0/1), mode(0=ANC,1=ASM), voice(0/1), level(1..20), auto(0/1), sens(0)]
            let values = settings ?? .fallback
            let voiceByte: UInt8 = values.focusOnVoice ? 0x01 : 0x00
            let autoByte: UInt8 = values.autoAmbient ? 0x01 : 0x00
            payload.append(contentsOf: [voiceByte, UInt8(values.level), autoByte, 0x00])
        case .legacyV2:
            // Legacy V2 (`0x17`): 7-byte payload.
            payload.append(contentsOf: [settings?.focusOnVoice == true ? 0x01 : 0x00, UInt8(settings?.level ?? 0)])
        }
        return payload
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
    /// A `nil` mode is one this app does not know. `ambient` carries the settings reported outside Ambient mode.
    case noiseControl(NoiseControlMode?, format: NCASMFormat, ambient: AmbientSettings? = nil)
    case equalizer(EqualizerState)
    case dseeExtreme(Bool)
    case speakToChat(Bool)
    case multipoint(Bool)
    case connectedDevices([String])
    case pauseWhenRemoved(Bool)
    case autoPowerOff(AutoPowerOffMode)
    case unhandled(command: UInt8, payload: Data)
}
