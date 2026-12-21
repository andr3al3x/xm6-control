import Foundation

extension OutgoingCommand {
    /// The GET that reports what a SET actually changed.
    var readBack: OutgoingCommand? {
        switch self {
        case .setNoiseControl(_, let format): return .getNoiseControl(format: format)
        case .setEqualizerPreset, .setEqualizerCustom: return .getEqualizer
        case .setDSEE: return .getDSEE
        case .setSpeakToChat: return .getSpeakToChat
        case .setMultipoint: return .getMultipoint
        case .setPauseWhenRemoved: return .getPauseWhenRemoved
        case .setAutoPowerOff: return .getAutoPowerOff
        case .getProtocolInfo, .getDeviceModelName, .getFirmwareVersion, .getSupportFunctions,
            .getAudioCodec, .getBattery, .getNoiseControl, .getEqualizer, .getDSEE,
            .getSpeakToChat, .getMultipoint, .getConnectedDevices, .getPauseWhenRemoved, .getAutoPowerOff:
            return nil
        }
    }
}

extension IncomingEvent {
    /// The GET whose setting this event reports, for settings the app can change.
    var readBack: OutgoingCommand? {
        switch self {
        case .noiseControl(_, let format, _): return .getNoiseControl(format: format)
        case .equalizer: return .getEqualizer
        case .dseeExtreme: return .getDSEE
        case .speakToChat: return .getSpeakToChat
        case .multipoint: return .getMultipoint
        case .pauseWhenRemoved: return .getPauseWhenRemoved
        case .autoPowerOff: return .getAutoPowerOff
        case .protocolInfo, .deviceModelName, .firmwareVersion, .supportFunctions, .audioCodec, .battery,
            .connectedDevices, .unhandled:
            return nil
        }
    }
}

extension MDRFrame {
    /// Unsolicited NTFY rather than the RET answering a GET.
    var isNotification: Bool {
        guard let opcode = payload.first else { return false }
        if dataType == .dataMdrNo2 {
            return opcode == MDRInquiredType.table2PairingNtfyParam
        }
        switch MDRCommandID(rawValue: opcode) {
        case .powerNtfyStatus, .powerNtfyParam, .eqNtfyParam, .ncAsmNtfyParam, .audioNtfyParam, .systemNtfyParam:
            return true
        default: return false
        }
    }
}
