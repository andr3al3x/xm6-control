import Foundation

extension HeadsetState {
    mutating func apply(_ event: IncomingEvent) {
        switch event {
        case .protocolInfo, .supportFunctions, .unhandled:
            break
        case .deviceModelName(let name):
            if !name.isEmpty { deviceName = name }
        case .firmwareVersion(let version):
            if !version.isEmpty { firmwareVersion = version }
        case .audioCodec(let codec):
            audioCodec = codec
        case .battery(let status):
            battery = status
        case .noiseControl(let mode, _, let ambient):
            noiseControl = mode
            ambientSettings = mode?.ambientSettings ?? ambient ?? ambientSettings
        case .equalizer(let eq):
            equalizer = eq
        case .dseeExtreme(let enabled):
            smartFeatures.dseeExtremeEnabled = enabled
        case .speakToChat(let enabled):
            smartFeatures.speakToChatEnabled = enabled
        case .multipoint(let enabled):
            smartFeatures.multipointEnabled = enabled
        case .connectedDevices(let devices):
            smartFeatures.connectedDevices = devices
        case .pauseWhenRemoved(let enabled):
            smartFeatures.pauseWhenTakenOff = enabled
        case .autoPowerOff(let mode):
            smartFeatures.autoPowerOff = mode
        }
    }

    /// Applies the expected result of a mutation; queries change nothing.
    mutating func apply(_ command: OutgoingCommand) {
        switch command {
        case .setNoiseControl(let mode, _):
            noiseControl = mode
            ambientSettings = mode.ambientSettings ?? ambientSettings
        case .setEqualizerPreset(let preset):
            if equalizer?.preset != preset {
                equalizer = EqualizerState(preset: preset)
            }
        case .setEqualizerCustom(let preset, let bands):
            equalizer = EqualizerState(preset: preset, bands: EqualizerState.normalizedBands(bands))
        case .setDSEE(let enabled):
            smartFeatures.dseeExtremeEnabled = enabled
        case .setSpeakToChat(let enabled):
            smartFeatures.speakToChatEnabled = enabled
        case .setMultipoint(let enabled):
            smartFeatures.multipointEnabled = enabled
        case .setPauseWhenRemoved(let enabled):
            smartFeatures.pauseWhenTakenOff = enabled
        case .setAutoPowerOff(let mode):
            smartFeatures.autoPowerOff = mode
        case .getProtocolInfo, .getDeviceModelName, .getFirmwareVersion, .getSupportFunctions,
            .getAudioCodec, .getBattery, .getNoiseControl, .getEqualizer, .getDSEE,
            .getSpeakToChat, .getMultipoint, .getConnectedDevices, .getPauseWhenRemoved, .getAutoPowerOff:
            break
        }
    }
}

extension NoiseControlMode {
    var ambientSettings: AmbientSettings? {
        guard case .ambientSound(let level, let focusOnVoice, let autoAmbient) = self else { return nil }
        return AmbientSettings(level: level, focusOnVoice: focusOnVoice, autoAmbient: autoAmbient)
    }
}

extension OutgoingCommand {
    var ambientSettings: AmbientSettings? {
        guard case .setNoiseControl(let mode, _) = self else { return nil }
        return mode.ambientSettings
    }
}
