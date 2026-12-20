import AppKit
import Combine
import Foundation
import XM6Protocol

public struct ProtocolLogEntry: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let direction: LogDirection
    public let summary: String
    public let hex: String

    public init(direction: LogDirection, summary: String, hex: String) {
        self.direction = direction
        self.summary = summary
        self.hex = hex
    }
}

/// Configuration for `HeadsetConnection` timers and auto-reconnect behavior.
public struct HeadsetConnectionConfig: Sendable {
    public let ackTimeoutNanoseconds: UInt64
    public let handshakeTimeoutNanoseconds: UInt64
    public let batteryPollIntervalNanoseconds: UInt64
    public let reconnectDelaysNanoseconds: [UInt64]
    public let autoConnectOnLaunch: Bool
    public let observeSystemWake: Bool

    public init(
        ackTimeoutNanoseconds: UInt64 = 1_500_000_000,
        handshakeTimeoutNanoseconds: UInt64 = 5_000_000_000,
        batteryPollIntervalNanoseconds: UInt64 = 60_000_000_000,
        reconnectDelaysNanoseconds: [UInt64] = [
            2_000_000_000,
            5_000_000_000,
            10_000_000_000,
            20_000_000_000,
        ],
        autoConnectOnLaunch: Bool = true,
        observeSystemWake: Bool = true
    ) {
        self.ackTimeoutNanoseconds = ackTimeoutNanoseconds
        self.handshakeTimeoutNanoseconds = handshakeTimeoutNanoseconds
        self.batteryPollIntervalNanoseconds = batteryPollIntervalNanoseconds
        self.reconnectDelaysNanoseconds = reconnectDelaysNanoseconds
        self.autoConnectOnLaunch = autoConnectOnLaunch
        self.observeSystemWake = observeSystemWake
    }
}

/// `@MainActor` connection coordinator owning `BluetoothTransport`, `MDRSession`,
/// ACK/handshake/poll timers, auto-reconnect backoff, and the protocol log ring buffer.
@MainActor
public final class HeadsetConnection: ObservableObject {
    @Published public private(set) var connectionState: ConnectionState = .disconnected
    @Published public private(set) var headsetState: HeadsetState = HeadsetState()
    @Published public private(set) var pairedDevices: [BluetoothDeviceInfo] = []
    @Published public var selectedDevice: BluetoothDeviceInfo?
    @Published public private(set) var logs: [ProtocolLogEntry] = []

    public var detectedNcAsmFormat: NCASMFormat { session.detectedNcAsmFormat }

    private let transport: BluetoothTransport
    private let config: HeadsetConnectionConfig
    private var session = MDRSession()

    private var connectTask: Task<Void, Never>?
    private var ackTimeoutTask: Task<Void, Never>?
    private var handshakeTimeoutTask: Task<Void, Never>?
    private var batteryPollTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var wakeCancellable: AnyCancellable?

    private var activeDeviceInfo: BluetoothDeviceInfo?
    private var lastAutoReconnectDevice: BluetoothDeviceInfo?
    private var reconnectAttempt = 0
    private var suppressAutoReconnect = false
    private let maxLogEntries = 120

    public init(
        transport: BluetoothTransport = IOBluetoothRFCOMMTransport(),
        config: HeadsetConnectionConfig = HeadsetConnectionConfig()
    ) {
        self.transport = transport
        self.config = config
        bindTransportCallbacks()
        refreshPairedDevices()

        if config.observeSystemWake {
            observeWakeNotifications()
        }

        if config.autoConnectOnLaunch,
            let candidate = selectedDevice,
            candidate.isLikelySonyHeadset && candidate.isConnected
        {
            connect(to: candidate)
        }
    }

    // MARK: - Discovery & Connection Lifecycle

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
        lastAutoReconnectDevice = device
        suppressAutoReconnect = false
        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil

        startConnectionAttempt(to: device)
    }

    public func disconnect() {
        suppressAutoReconnect = true
        tearDownConnection(
            targetState: .disconnected,
            logMessage: "Disconnected by user.",
            scheduleReconnect: false
        )
    }

    public func sendCommands(_ commands: [OutgoingCommand]) {
        guard connectionState.isConnected || connectionState.isBusy else { return }
        if commands.contains(.powerOff) {
            suppressAutoReconnect = true
        }
        let effects = session.enqueue(commands)
        process(effects)
    }

    public func refreshAllState() {
        guard connectionState.isConnected else { return }
        sendCommands([
            .getAudioCodec,
            .getBattery,
            .getNoiseControl(format: session.detectedNcAsmFormat),
            .getEqualizer,
            .getDSEE,
            .getSpeakToChat,
            .getMultipoint,
            .getConnectedDevices,
            .getPauseWhenRemoved,
            .getAutoPowerOff,
        ])
    }

    public func clearLogs() {
        logs.removeAll()
    }

    public func formattedLogs() -> String {
        logs.map { entry in
            entry.hex.isEmpty
                ? "[\(entry.direction.rawValue)] \(entry.summary)"
                : "[\(entry.direction.rawValue)] \(entry.summary) | \(entry.hex)"
        }.joined(separator: "\n")
    }

    // MARK: - Internal Connection & Session Wiring

    private func startConnectionAttempt(to device: BluetoothDeviceInfo) {
        tearDownConnection(targetState: .connecting(deviceName: device.name), logMessage: nil, scheduleReconnect: false)
        activeDeviceInfo = device
        appendLog(direction: .info, summary: "Opening RFCOMM to \(device.name) (\(device.address))", hex: "")

        connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.transport.connect(to: device)
                guard !Task.isCancelled else { return }
                let resetEffects = self.session.reset()
                self.process(resetEffects)
                self.connectionState = .handshaking(deviceName: device.name)
                self.appendLog(direction: .info, summary: "RFCOMM connected; starting MDR V2 handshake", hex: "")
                self.startHandshakeTimeout(deviceName: device.name)
                let syncEffects = self.session.enqueue(MDRSession.initialSyncCommands)
                self.process(syncEffects)
            } catch {
                guard !Task.isCancelled else { return }
                self.tearDownConnection(
                    targetState: .failed(reason: error.localizedDescription),
                    logMessage: "Connect failed: \(error.localizedDescription)",
                    scheduleReconnect: !self.suppressAutoReconnect
                )
            }
        }
    }

    private func bindTransportCallbacks() {
        transport.onDataReceived = { [weak self] data in
            guard let self else { return }
            let effects = self.session.receive(data)
            self.process(effects)
        }

        transport.onDisconnected = { [weak self] reason in
            guard let self else { return }
            self.tearDownConnection(
                targetState: .disconnected,
                logMessage: reason ?? "RFCOMM channel closed.",
                scheduleReconnect: !self.suppressAutoReconnect
            )
        }
    }

    private func tearDownConnection(
        targetState: ConnectionState,
        logMessage: String?,
        scheduleReconnect: Bool
    ) {
        connectTask?.cancel()
        connectTask = nil
        ackTimeoutTask?.cancel()
        ackTimeoutTask = nil
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        batteryPollTask?.cancel()
        batteryPollTask = nil

        transport.disconnect()
        _ = session.reset()
        headsetState = session.state
        activeDeviceInfo = nil
        connectionState = targetState

        if let logMessage {
            appendLog(direction: .info, summary: logMessage, hex: "")
        }

        if scheduleReconnect {
            scheduleAutoReconnectIfEligible()
        }
    }

    private func process(_ effects: [SessionEffect]) {
        for effect in effects {
            switch effect {
            case .sendWireData(let data, let description):
                do {
                    try transport.send(data)
                } catch {
                    appendLog(
                        direction: .info,
                        summary: "TX error (\(description)): \(error.localizedDescription)",
                        hex: data.hexString
                    )
                    // Roll back pending optimistic state if a command (not an ACK) failed to transmit.
                    if !description.hasPrefix("ACK") {
                        let rollbackEffects = session.handleSendFailure()
                        process(rollbackEffects)
                    }
                }

            case .startAckTimer:
                startAckTimer()

            case .cancelAckTimer:
                ackTimeoutTask?.cancel()
                ackTimeoutTask = nil

            case .handshakeCompleted:
                handshakeTimeoutTask?.cancel()
                handshakeTimeoutTask = nil
                reconnectAttempt = 0
                let name = session.state.deviceName ?? activeDeviceInfo?.name ?? "WH-1000XM6"
                connectionState = .connected(deviceName: name)
                startBatteryPolling()

            case .stateChanged:
                headsetState = session.state
                if let name = headsetState.deviceName, connectionState.isConnected {
                    connectionState = .connected(deviceName: name)
                }

            case .receivedEvent:
                break

            case .protocolError(let error):
                appendLog(direction: .info, summary: "Protocol: \(error.localizedDescription)", hex: "")

            case .log(let direction, let hex, let summary):
                appendLog(direction: direction, summary: summary, hex: hex)
            }
        }
    }

    // MARK: - Timers & Auto-Reconnect

    private func startAckTimer() {
        ackTimeoutTask?.cancel()
        let timeout = config.ackTimeoutNanoseconds
        ackTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeout)
            guard !Task.isCancelled, let self else { return }
            let effects = self.session.handleAckTimeout()
            self.process(effects)
        }
    }

    private func startHandshakeTimeout(deviceName: String) {
        handshakeTimeoutTask?.cancel()
        let timeout = config.handshakeTimeoutNanoseconds
        handshakeTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeout)
            guard !Task.isCancelled, let self, !self.session.hasCompletedHandshake else { return }
            self.tearDownConnection(
                targetState: .failed(reason: "\(deviceName) did not respond to MDR V2 handshake."),
                logMessage: "Handshake timed out for \(deviceName).",
                scheduleReconnect: !self.suppressAutoReconnect
            )
        }
    }

    private func startBatteryPolling() {
        batteryPollTask?.cancel()
        let interval = config.batteryPollIntervalNanoseconds
        batteryPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self, self.connectionState.isConnected else { break }
                self.sendCommands([.getBattery])
            }
        }
    }

    private func scheduleAutoReconnectIfEligible() {
        guard !suppressAutoReconnect,
            let target = lastAutoReconnectDevice,
            reconnectAttempt < config.reconnectDelaysNanoseconds.count
        else { return }

        let delay = config.reconnectDelaysNanoseconds[reconnectAttempt]
        reconnectAttempt += 1
        let attemptNumber = reconnectAttempt
        let seconds = Double(delay) / 1_000_000_000
        appendLog(
            direction: .info,
            summary: String(format: "Auto-reconnect #%d to %@ in %.1fs", attemptNumber, target.name, seconds),
            hex: ""
        )

        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, !self.suppressAutoReconnect else { return }
            self.refreshPairedDevices()
            if let refreshed = self.pairedDevices.first(where: { $0.id == target.id }) {
                self.startConnectionAttempt(to: refreshed)
            }
        }
    }

    private func observeWakeNotifications() {
        wakeCancellable = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self,
                    !self.suppressAutoReconnect,
                    !self.connectionState.isConnected,
                    !self.connectionState.isBusy
                else { return }
                self.refreshPairedDevices()
                if let target = self.lastAutoReconnectDevice ?? self.selectedDevice,
                    target.isLikelySonyHeadset
                {
                    self.reconnectAttempt = 0
                    self.startConnectionAttempt(to: target)
                }
            }
    }

    private func appendLog(direction: LogDirection, summary: String, hex: String) {
        logs.append(ProtocolLogEntry(direction: direction, summary: summary, hex: hex))
        if logs.count > maxLogEntries {
            logs.removeFirst(logs.count - maxLogEntries)
        }
    }
}
