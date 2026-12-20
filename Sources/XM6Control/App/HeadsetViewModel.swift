import AppKit
import Foundation
import SwiftUI
import XM6Protocol

public struct ProtocolLogEntry: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let direction: LogDirection
    public let summary: String
    public let hex: String
}

/// Main-actor view model bridging `MDRSession` (pure protocol state machine)
/// and `BluetoothTransport` (`IOBluetooth`) to SwiftUI.
@MainActor
public final class HeadsetViewModel: ObservableObject {
    @Published public private(set) var connectionState: ConnectionState = .disconnected
    @Published public private(set) var headsetState: HeadsetState = HeadsetState()
    @Published public private(set) var pairedDevices: [BluetoothDeviceInfo] = []
    @Published public var selectedDevice: BluetoothDeviceInfo?
    @Published public private(set) var logs: [ProtocolLogEntry] = []
    @Published public var selectedTab: ControlTab = .sound
    @Published public var showPowerOffConfirm: Bool = false
    @Published public private(set) var launchAtLogin: Bool = false
    @Published public private(set) var launchAtLoginError: String?

    private let transport: BluetoothTransport
    private let launchAtLoginManager: LaunchAtLoginManaging
    private var session = MDRSession()
    private var connectTask: Task<Void, Never>?
    private var ackTimeoutTask: Task<Void, Never>?
    private var batteryPollTask: Task<Void, Never>?
    private var ambientDebounceTask: Task<Void, Never>?
    private let maxLogEntries = 120
    private let ackTimeoutNanoseconds: UInt64 = 1_500_000_000 // 1.5s

    public init(
        transport: BluetoothTransport? = nil,
        launchAtLoginManager: LaunchAtLoginManaging? = nil
    ) {
        self.transport = transport ?? IOBluetoothRFCOMMTransport()
        self.launchAtLoginManager = launchAtLoginManager ?? SystemLaunchAtLoginManager()
        self.launchAtLogin = self.launchAtLoginManager.isEnabled
        bindTransportCallbacks()
        refreshPairedDevices()
    }

    // MARK: - Connection & Discovery

    public func refreshPairedDevices() {
        pairedDevices = transport.pairedDevices()
        if selectedDevice == nil || !pairedDevices.contains(where: { $0.id == selectedDevice?.id }) {
            selectedDevice =
                pairedDevices.first(where: { $0.isLikelyXM6 })
                ?? pairedDevices.first(where: { $0.isLikelySonyHeadset })
                ?? pairedDevices.first
        }
    }

    public func connectSelectedDevice() {
        if selectedDevice == nil {
            refreshPairedDevices()
        }
        guard let device = selectedDevice else {
            connectionState = .failed(reason: "No paired Bluetooth devices found.")
            return
        }
        connect(to: device)
    }

    public func connect(to device: BluetoothDeviceInfo) {
        selectedDevice = device
        connectTask?.cancel()
        disconnectInternal(updateState: false)
        connectionState = .connecting(deviceName: device.name)
        appendLog(direction: .info, summary: "Opening RFCOMM to \(device.name) (\(device.address))", hex: "")

        connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.transport.connect(to: device)
                guard !Task.isCancelled else { return }
                self.session.reset()
                self.connectionState = .handshaking(deviceName: device.name)
                self.appendLog(direction: .info, summary: "RFCOMM connected; starting MDR V2 sync", hex: "")
                let effects = self.session.enqueue(MDRSession.initialSyncCommands)
                self.process(effects)
                self.connectionState = .connected(deviceName: device.name)
                self.startBatteryPolling()
            } catch {
                guard !Task.isCancelled else { return }
                self.connectionState = .failed(reason: error.localizedDescription)
                self.appendLog(direction: .info, summary: "Connect failed: \(error.localizedDescription)", hex: "")
            }
        }
    }

    public func disconnect() {
        disconnectInternal(updateState: true)
    }

    public func refreshAllState() {
        guard connectionState.isConnected else { return }
        sendCommands([
            .getAudioCodec,
            .getBattery,
            .getNoiseControl(inquiredType: session.detectedNcAsmType),
            .getEqualizer,
            .getDSEE,
            .getSpeakToChat,
            .getMultipoint,
            .getPauseWhenRemoved,
            .getAutoPowerOff,
        ])
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            try launchAtLoginManager.setEnabled(enabled)
            launchAtLogin = launchAtLoginManager.isEnabled
        } catch {
            launchAtLogin = launchAtLoginManager.isEnabled
            launchAtLoginError = error.localizedDescription
            appendLog(direction: .info, summary: "Launch at Login error: \(error.localizedDescription)", hex: "")
        }
    }

    // MARK: - Headset Controls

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
        headsetState.noiseControl = mode
        if case .ambientSound(let level, let focus, let autoAmbient) = mode {
            headsetState.lastAmbientLevel = level
            headsetState.lastFocusOnVoice = focus
            headsetState.lastAutoAmbient = autoAmbient
        }
        sendCommands([.setNoiseControl(mode, inquiredType: session.detectedNcAsmType)])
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
        headsetState.noiseControl = mode
        headsetState.lastAmbientLevel = clamped

        ambientDebounceTask?.cancel()
        if immediate {
            sendCommands([.setNoiseControl(mode, inquiredType: session.detectedNcAsmType)])
        } else {
            ambientDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000) // 120ms debounce while dragging
                guard !Task.isCancelled, let self, self.connectionState.isConnected else { return }
                self.sendCommands([.setNoiseControl(mode, inquiredType: self.session.detectedNcAsmType)])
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
        headsetState.equalizer.preset = preset
        if preset.isCustom {
            sendCommands([.setEqualizerCustom(preset: preset, bands: headsetState.equalizer.bands)])
        } else {
            sendCommands([.setEqualizerPreset(preset)])
        }
    }

    public func setEqualizerBand(index: Int, gain: Int) {
        guard connectionState.isConnected,
            index >= 0,
            index < EqualizerState.bandCount
        else { return }
        let clamped = EqualizerState.clampedGain(gain)
        headsetState.equalizer.bands[index] = clamped
        if !headsetState.equalizer.preset.isCustom {
            headsetState.equalizer.preset = .manual
        }
        sendCommands([.setEqualizerCustom(preset: headsetState.equalizer.preset, bands: headsetState.equalizer.bands)])
    }

    public func resetEqualizerBands() {
        guard connectionState.isConnected else { return }
        headsetState.equalizer.bands = Array(repeating: 0, count: EqualizerState.bandCount)
        if !headsetState.equalizer.preset.isCustom {
            headsetState.equalizer.preset = .custom1
        }
        sendCommands([.setEqualizerCustom(preset: headsetState.equalizer.preset, bands: headsetState.equalizer.bands)])
    }

    public func applyCuratedEQProfile(_ profile: CuratedEQProfile) {
        guard connectionState.isConnected else { return }
        let targetPreset: EQPreset = headsetState.equalizer.preset.isCustom ? headsetState.equalizer.preset : .custom1
        headsetState.equalizer = EqualizerState(preset: targetPreset, bands: profile.bands)
        sendCommands([.setEqualizerCustom(preset: targetPreset, bands: profile.bands)])
    }

    public func setDSEE(_ enabled: Bool) {
        guard connectionState.isConnected else { return }
        headsetState.smartFeatures.dseeExtremeEnabled = enabled
        sendCommands([.setDSEE(enabled)])
    }

    public func setSpeakToChat(_ enabled: Bool) {
        guard connectionState.isConnected else { return }
        headsetState.smartFeatures.speakToChatEnabled = enabled
        sendCommands([.setSpeakToChat(enabled)])
    }

    public func setMultipoint(_ enabled: Bool) {
        guard connectionState.isConnected else { return }
        headsetState.smartFeatures.multipointEnabled = enabled
        sendCommands([.setMultipoint(enabled)])
    }

    public func setPauseWhenRemoved(_ enabled: Bool) {
        guard connectionState.isConnected else { return }
        headsetState.smartFeatures.pauseWhenTakenOff = enabled
        sendCommands([.setPauseWhenRemoved(enabled)])
    }

    public func setAutoPowerOff(_ mode: AutoPowerOffMode) {
        guard connectionState.isConnected else { return }
        headsetState.smartFeatures.autoPowerOff = mode
        sendCommands([.setAutoPowerOff(mode)])
    }

    public func powerOffHeadset() {
        guard connectionState.isConnected else { return }
        sendCommands([.powerOff])
    }

    public func clearLogs() {
        logs.removeAll()
    }

    public func copyLogsToPasteboard() {
        let text = logs.map { entry in
            entry.hex.isEmpty
                ? "[\(entry.direction.rawValue)] \(entry.summary)"
                : "[\(entry.direction.rawValue)] \(entry.summary) | \(entry.hex)"
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
        case .off:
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
        }
        if let battery = headsetState.battery {
            return "WH-1000XM6 — \(mode), \(battery.level)%"
        }
        return "WH-1000XM6 — \(mode)"
    }

    // MARK: - Internal Transport & Session Wiring

    private func bindTransportCallbacks() {
        transport.onDataReceived = { [weak self] data in
            guard let self else { return }
            let effects = self.session.receive(data)
            self.process(effects)
        }

        transport.onDisconnected = { [weak self] reason in
            guard let self else { return }
            self.connectTask?.cancel()
            self.ackTimeoutTask?.cancel()
            self.batteryPollTask?.cancel()
            self.ambientDebounceTask?.cancel()
            self.session.reset()
            self.connectionState = .disconnected
            self.headsetState.battery = nil
            self.headsetState.audioCodec = nil
            self.showPowerOffConfirm = false
            if let reason {
                self.appendLog(direction: .info, summary: reason, hex: "")
            }
        }
    }

    private func disconnectInternal(updateState: Bool) {
        ackTimeoutTask?.cancel()
        batteryPollTask?.cancel()
        ambientDebounceTask?.cancel()
        transport.disconnect()
        session.reset()
        showPowerOffConfirm = false
        if updateState {
            connectionState = .disconnected
            headsetState.battery = nil
            headsetState.audioCodec = nil
        }
    }

    private func sendCommands(_ commands: [OutgoingCommand]) {
        let effects = session.enqueue(commands)
        process(effects)
    }

    private func process(_ effects: [SessionEffect]) {
        for effect in effects {
            switch effect {
            case .sendWireData(let data, _):
                do {
                    try transport.send(data)
                } catch {
                    appendLog(direction: .info, summary: "TX error: \(error.localizedDescription)", hex: data.hexString)
                }

            case .receivedEvent:
                headsetState = session.state
                if let name = headsetState.deviceName, connectionState.isConnected {
                    connectionState = .connected(deviceName: name)
                }

            case .protocolError(let error):
                appendLog(direction: .info, summary: "Protocol: \(error.localizedDescription)", hex: "")

            case .log(let direction, let hex, let summary):
                appendLog(direction: direction, summary: summary, hex: hex)
            }
        }

        scheduleAckTimerIfNeeded()
    }

    private func scheduleAckTimerIfNeeded() {
        ackTimeoutTask?.cancel()
        guard session.inFlight != nil else { return }
        ackTimeoutTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: self.ackTimeoutNanoseconds)
            guard !Task.isCancelled else { return }
            let effects = self.session.handleAckTimeout()
            self.process(effects)
        }
    }

    private func startBatteryPolling() {
        batteryPollTask?.cancel()
        batteryPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000) // every 60s
                guard !Task.isCancelled, let self, self.connectionState.isConnected else { break }
                self.sendCommands([.getBattery])
            }
        }
    }

    private func appendLog(direction: LogDirection, summary: String, hex: String) {
        logs.append(ProtocolLogEntry(timestamp: Date(), direction: direction, summary: summary, hex: hex))
        if logs.count > maxLogEntries {
            logs.removeFirst(logs.count - maxLogEntries)
        }
    }
}
