import AppKit
import Combine
import Foundation
import XM6Protocol

public enum ControlTab: String, CaseIterable, Identifiable, Sendable {
    case sound = "Sound"
    case eq = "EQ"
    case system = "System"
    case device = "Device"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .sound: return "waveform"
        case .eq: return "slider.vertical.3"
        case .system: return "gearshape"
        case .device: return "antenna.radiowaves.left.and.right"
        }
    }
}

/// Thin SwiftUI adapter over `HeadsetConnection` and `LaunchAtLoginManaging`.
/// Never owns or mutates `HeadsetState` directly — all state flows from `HeadsetConnection` (`MDRSession`).
@MainActor
public final class HeadsetViewModel: ObservableObject {
    @Published public var selectedTab: ControlTab = .sound
    @Published public var showPowerOffConfirm: Bool = false
    @Published public private(set) var launchAtLogin: Bool = false
    @Published public private(set) var launchAtLoginError: String?

    public let connection: HeadsetConnection
    private let launchAtLoginManager: LaunchAtLoginManaging
    private var ambientDebounceTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    public var connectionState: ConnectionState { connection.connectionState }
    public var headsetState: HeadsetState { connection.headsetState }
    public var pairedDevices: [BluetoothDeviceInfo] { connection.pairedDevices }
    public var logs: [ProtocolLogEntry] { connection.logs }

    public var selectedDevice: BluetoothDeviceInfo? {
        get { connection.selectedDevice }
        set { connection.selectedDevice = newValue }
    }

    public init(
        connection: HeadsetConnection? = nil,
        launchAtLoginManager: LaunchAtLoginManaging = SystemLaunchAtLoginManager()
    ) {
        self.connection = connection ?? HeadsetConnection()
        self.launchAtLoginManager = launchAtLoginManager
        self.launchAtLogin = launchAtLoginManager.isEnabled

        self.connection.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.connection.$connectionState
            .sink { [weak self] state in
                if !state.isConnected {
                    self?.showPowerOffConfirm = false
                    self?.ambientDebounceTask?.cancel()
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Connection & System Actions

    public func refreshPairedDevices() {
        connection.refreshPairedDevices()
    }

    public func connectSelectedDevice() {
        connection.connectSelectedDevice()
    }

    public func disconnect() {
        connection.disconnect()
    }

    public func refreshAllState() {
        connection.refreshAllState()
    }

    public func clearLogs() {
        connection.clearLogs()
    }

    public func copyLogsToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(connection.formattedLogs(), forType: .string)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            try launchAtLoginManager.setEnabled(enabled)
            launchAtLogin = launchAtLoginManager.isEnabled
        } catch {
            launchAtLogin = launchAtLoginManager.isEnabled
            launchAtLoginError = error.localizedDescription
        }
    }

    // MARK: - Menu Bar Display Helpers

    public var menuBarIconName: String {
        guard connectionState.isConnected else {
            return "headphones"
        }
        switch headsetState.noiseControl {
        case .noiseCanceling:
            return "waveform.slash"
        case .ambientSound:
            return "ear.and.waveform"
        case .off, .none:
            return "headphones"
        }
    }

    public var menuBarAccessibilityLabel: String {
        guard connectionState.isConnected else {
            return "XM6Control — Disconnected"
        }
        let mode: String
        switch headsetState.noiseControl {
        case .noiseCanceling: mode = "Noise Canceling"
        case .ambientSound: mode = "Ambient Sound"
        case .off: mode = "Noise Control Off"
        case .none: mode = "Syncing"
        }
        if let battery = headsetState.battery {
            return "WH-1000XM6 — \(mode), \(battery.level)%"
        }
        return "WH-1000XM6 — \(mode)"
    }
}

// MARK: - Headset Control Intents

extension HeadsetViewModel {
    public func setNoiseControlKind(_ kind: NoiseControlKind) {
        let mode: NoiseControlMode
        switch kind {
        case .noiseCanceling:
            mode = .noiseCanceling
        case .ambientSound:
            mode = .ambientSound(
                level: headsetState.lastAmbientLevel,
                focusOnVoice: headsetState.lastFocusOnVoice,
                autoAmbient: headsetState.lastAutoAmbient
            )
        case .off:
            mode = .off
        }
        setNoiseControl(mode)
    }

    public func setNoiseControl(_ mode: NoiseControlMode) {
        guard connectionState.isConnected else { return }
        connection.sendCommands([.setNoiseControl(mode, format: connection.detectedNcAsmFormat)])
    }

    public func setAmbientLevel(_ level: Int, immediate: Bool = false) {
        guard connectionState.isConnected else { return }
        let clamped = NoiseControlMode.clampedAmbientLevel(level)
        let focus: Bool
        let autoAmbient: Bool
        if case .ambientSound(_, let currentFocus, let currentAuto) = headsetState.noiseControl {
            focus = currentFocus
            autoAmbient = currentAuto
        } else {
            focus = headsetState.lastFocusOnVoice
            autoAmbient = headsetState.lastAutoAmbient
        }
        let mode: NoiseControlMode = .ambientSound(level: clamped, focusOnVoice: focus, autoAmbient: autoAmbient)

        ambientDebounceTask?.cancel()
        if immediate {
            connection.sendCommands([.setNoiseControl(mode, format: connection.detectedNcAsmFormat)])
        } else {
            ambientDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, let self, self.connectionState.isConnected else { return }
                self.connection.sendCommands([.setNoiseControl(mode, format: self.connection.detectedNcAsmFormat)])
            }
        }
    }

    public func setFocusOnVoice(_ enabled: Bool) {
        let level: Int
        let autoAmbient: Bool
        if case .ambientSound(let currentLevel, _, let currentAuto) = headsetState.noiseControl {
            level = currentLevel
            autoAmbient = currentAuto
        } else {
            level = headsetState.lastAmbientLevel
            autoAmbient = headsetState.lastAutoAmbient
        }
        setNoiseControl(.ambientSound(level: level, focusOnVoice: enabled, autoAmbient: autoAmbient))
    }

    public func setAutoAmbient(_ enabled: Bool) {
        let level: Int
        let focus: Bool
        if case .ambientSound(let currentLevel, let currentFocus, _) = headsetState.noiseControl {
            level = currentLevel
            focus = currentFocus
        } else {
            level = headsetState.lastAmbientLevel
            focus = headsetState.lastFocusOnVoice
        }
        setNoiseControl(.ambientSound(level: level, focusOnVoice: focus, autoAmbient: enabled))
    }

    public func setEqualizerPreset(_ preset: EQPreset) {
        guard connectionState.isConnected else { return }
        let currentBands = headsetState.equalizer?.bands ?? Array(repeating: 0, count: EqualizerState.bandCount)
        if preset.isCustom {
            connection.sendCommands([.setEqualizerCustom(preset: preset, bands: currentBands)])
        } else {
            connection.sendCommands([.setEqualizerPreset(preset)])
        }
    }

    public func setEqualizerBand(index: Int, gain: Int) {
        guard connectionState.isConnected,
            index >= 0,
            index < EqualizerState.bandCount
        else { return }
        var bands = headsetState.equalizer?.bands ?? Array(repeating: 0, count: EqualizerState.bandCount)
        bands[index] = EqualizerState.clampedGain(gain)
        let currentPreset = headsetState.equalizer?.preset ?? .custom1
        let targetPreset: EQPreset = currentPreset.isCustom ? currentPreset : .manual
        connection.sendCommands([.setEqualizerCustom(preset: targetPreset, bands: bands)])
    }

    public func resetEqualizerBands() {
        guard connectionState.isConnected else { return }
        let flat = Array(repeating: 0, count: EqualizerState.bandCount)
        let currentPreset = headsetState.equalizer?.preset ?? .custom1
        let targetPreset: EQPreset = currentPreset.isCustom ? currentPreset : .custom1
        connection.sendCommands([.setEqualizerCustom(preset: targetPreset, bands: flat)])
    }

    public func applyCuratedEQProfile(_ profile: CuratedEQProfile) {
        guard connectionState.isConnected else { return }
        let currentPreset = headsetState.equalizer?.preset ?? .custom1
        let targetPreset: EQPreset = currentPreset.isCustom ? currentPreset : .custom1
        connection.sendCommands([.setEqualizerCustom(preset: targetPreset, bands: profile.bands)])
    }

    public func setDSEE(_ enabled: Bool) {
        guard connectionState.isConnected else { return }
        connection.sendCommands([.setDSEE(enabled)])
    }

    public func setSpeakToChat(_ enabled: Bool) {
        guard connectionState.isConnected else { return }
        connection.sendCommands([.setSpeakToChat(enabled)])
    }

    public func setMultipoint(_ enabled: Bool) {
        guard connectionState.isConnected else { return }
        connection.sendCommands([.setMultipoint(enabled)])
    }

    public func setPauseWhenRemoved(_ enabled: Bool) {
        guard connectionState.isConnected else { return }
        connection.sendCommands([.setPauseWhenRemoved(enabled)])
    }

    public func setAutoPowerOff(_ mode: AutoPowerOffMode) {
        guard connectionState.isConnected else { return }
        connection.sendCommands([.setAutoPowerOff(mode)])
    }

    public func powerOffHeadset() {
        guard connectionState.isConnected else { return }
        connection.sendCommands([.powerOff])
    }
}
