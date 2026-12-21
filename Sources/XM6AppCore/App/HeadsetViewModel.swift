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
    @Published public private(set) var launchAtLogin: Bool = false
    @Published public private(set) var launchAtLoginError: String?
    @Published public private(set) var launchAtLoginRequiresApproval: Bool = false

    public let connection: HeadsetConnection
    private let launchAtLoginManager: LaunchAtLoginManaging
    private let ambientDebounceNanoseconds: UInt64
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
        launchAtLoginManager: LaunchAtLoginManaging = SystemLaunchAtLoginManager(),
        ambientDebounceNanoseconds: UInt64 = 120_000_000
    ) {
        self.connection = connection ?? HeadsetConnection()
        self.launchAtLoginManager = launchAtLoginManager
        self.ambientDebounceNanoseconds = ambientDebounceNanoseconds
        refreshLaunchAtLoginStatus()

        self.connection.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.connection.$connectionState
            .sink { [weak self] state in
                if !state.isConnected {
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
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        refreshLaunchAtLoginStatus()
    }

    /// The user can approve or remove the login item in System Settings while the app runs.
    public func refreshLaunchAtLoginStatus() {
        launchAtLogin = launchAtLoginManager.isEnabled
        launchAtLoginRequiresApproval = launchAtLoginManager.requiresApproval
    }

    public func openLoginItemsSettings() {
        launchAtLoginManager.openLoginItemsSettings()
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
            let ambient = headsetState.ambientSettings ?? .fallback
            mode = .ambientSound(
                level: ambient.level,
                focusOnVoice: ambient.focusOnVoice,
                autoAmbient: ambient.autoAmbient
            )
        case .off:
            mode = .off
        }
        setNoiseControl(mode)
    }

    public func setNoiseControl(_ mode: NoiseControlMode) {
        guard connectionState.isConnected else { return }
        ambientDebounceTask?.cancel()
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
            let ambient = headsetState.ambientSettings ?? .fallback
            focus = ambient.focusOnVoice
            autoAmbient = ambient.autoAmbient
        }
        let mode: NoiseControlMode = .ambientSound(level: clamped, focusOnVoice: focus, autoAmbient: autoAmbient)

        ambientDebounceTask?.cancel()
        if immediate {
            connection.sendCommands([.setNoiseControl(mode, format: connection.detectedNcAsmFormat)])
        } else {
            let delay = ambientDebounceNanoseconds
            ambientDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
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
            let ambient = headsetState.ambientSettings ?? .fallback
            level = ambient.level
            autoAmbient = ambient.autoAmbient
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
            let ambient = headsetState.ambientSettings ?? .fallback
            level = ambient.level
            focus = ambient.focusOnVoice
        }
        setNoiseControl(.ambientSound(level: level, focusOnVoice: focus, autoAmbient: enabled))
    }

    public func setEqualizerPreset(_ preset: EQPreset) {
        guard connectionState.isConnected else { return }
        connection.sendCommands([.setEqualizerPreset(preset)])
    }

    public func setEqualizerBand(index: Int, gain: Int) {
        guard connectionState.isConnected,
            index >= 0,
            index < EqualizerState.bandCount,
            let equalizer = headsetState.equalizer,
            var bands = equalizer.bands
        else { return }
        bands[index] = EqualizerState.clampedGain(gain)
        let targetPreset: EQPreset = equalizer.preset.isCustom ? equalizer.preset : .manual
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
}
