import Combine
import Foundation
import XM6Protocol

/// `@MainActor` connection coordinator owning `BluetoothTransport`, `MDRSession`,
/// ACK/handshake/poll/deadline timers, and the protocol log ring buffer.
@MainActor
public final class HeadsetConnection: ObservableObject {
    @Published public private(set) var connectionState: ConnectionState = .disconnected
    @Published public private(set) var headsetState: HeadsetState = HeadsetState()
    @Published public private(set) var pairedDevices: [BluetoothDeviceInfo] = []
    @Published public var selectedDevice: BluetoothDeviceInfo?
    @Published public private(set) var logs: [ProtocolLogEntry] = []

    public var detectedNcAsmFormat: NCASMFormat { session.detectedNcAsmFormat }
    public var isBluetoothAvailable: Bool { transport.isBluetoothAvailable }
    public var connectedDeviceID: String? { connectionState.isConnected ? activeDeviceInfo?.id : nil }

    let transport: BluetoothTransport
    private let config: HeadsetConnectionConfig
    private var session = MDRSession()

    private var connectTask: Task<Void, Never>?
    private var ackTimeoutTask: Task<Void, Never>?
    private var handshakeTimeoutTask: Task<Void, Never>?
    private var batteryPollTask: Task<Void, Never>?
    private var connectDeadlineTask: Task<Void, Never>?
    private var stabilityTask: Task<Void, Never>?
    var retryTask: Task<Void, Never>?
    var wakeCancellable: AnyCancellable?

    var reconnectPolicy: ReconnectPolicy
    private(set) var lastAttemptedDevice: BluetoothDeviceInfo?
    private var activeDeviceInfo: BluetoothDeviceInfo?
    /// Changes on every teardown, so effects of a torn-down session are dropped.
    private var sessionEpoch = 0
    private let maxLogEntries = 120

    public init(
        transport: BluetoothTransport = IOBluetoothRFCOMMTransport(),
        config: HeadsetConnectionConfig = HeadsetConnectionConfig()
    ) {
        self.transport = transport
        self.config = config
        self.reconnectPolicy = ReconnectPolicy(delaysNanoseconds: config.reconnectDelaysNanoseconds)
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
        selectedDevice =
            pairedDevices.first(where: { $0.id == selectedDevice?.id })
            ?? pairedDevices.first(where: { $0.isLikelyXM6 })
            ?? pairedDevices.first(where: { $0.isLikelySonyHeadset })
    }

    public func connectSelectedDevice() {
        if selectedDevice == nil {
            refreshPairedDevices()
        }
        guard let device = selectedDevice else {
            let reason: String
            if !transport.isBluetoothAvailable {
                reason = TransportError.bluetoothUnavailable.localizedDescription
            } else if pairedDevices.isEmpty {
                reason = "No paired Bluetooth devices found."
            } else {
                reason = "No supported Sony headset found. Choose a device."
            }
            connectionState = .failed(reason: reason)
            return
        }
        connect(to: device)
    }

    public func connect(to device: BluetoothDeviceInfo) {
        selectedDevice = device
        _ = reconnectPolicy.handle(.userConnected)
        startConnectionAttempt(to: device)
    }

    public func disconnect() {
        stopReconnecting()
        tearDownConnection(targetState: .disconnected, logMessage: "Disconnected by user.")
    }

    public func sendCommands(_ commands: [OutgoingCommand]) {
        guard connectionState.isConnected || connectionState.isBusy else { return }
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

    func startConnectionAttempt(to device: BluetoothDeviceInfo) {
        cancelRetry()
        tearDownConnection(targetState: .connecting(deviceName: device.name), logMessage: nil)
        _ = reconnectPolicy.handle(.attemptStarted)
        lastAttemptedDevice = device
        activeDeviceInfo = device
        appendLog(direction: .info, summary: "Opening RFCOMM to \(device.name) (\(device.address))", hex: "")
        startConnectDeadline(deviceName: device.name)

        connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.transport.connect(to: device)
                guard !Task.isCancelled else {
                    // No attempt or session owns the transport, so a late channel must not stay open.
                    if !self.connectionState.isConnected && !self.connectionState.isBusy {
                        self.transport.disconnect()
                    }
                    return
                }
                self.connectDeadlineTask?.cancel()
                // Data delivered while `connect` was returning may already have completed it.
                if !self.session.hasCompletedHandshake {
                    self.connectionState = .handshaking(deviceName: device.name)
                    self.startHandshakeTimeout(deviceName: device.name)
                }
                self.appendLog(direction: .info, summary: "RFCOMM connected; starting MDR V2 handshake", hex: "")
                self.process(self.session.enqueue(MDRSession.initialSyncCommands))
            } catch {
                guard !Task.isCancelled else { return }
                self.failAttempt(
                    reason: error.localizedDescription,
                    logMessage: "Connect failed: \(error.localizedDescription)"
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
            self?.handleUnexpectedDrop(logMessage: reason ?? "RFCOMM channel closed.")
        }

        transport.onDeviceConnected = { [weak self] id in
            self?.deviceConnected(id: id)
        }

        transport.onDeviceDisconnected = { [weak self] id in
            self?.deviceDisconnected(id: id)
        }
    }

    func tearDownConnection(targetState: ConnectionState, logMessage: String?) {
        sessionEpoch += 1
        connectTask?.cancel()
        connectTask = nil
        connectDeadlineTask?.cancel()
        connectDeadlineTask = nil
        ackTimeoutTask?.cancel()
        ackTimeoutTask = nil
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        batteryPollTask?.cancel()
        batteryPollTask = nil
        stabilityTask?.cancel()
        stabilityTask = nil

        transport.disconnect()
        _ = session.reset()
        headsetState = session.state
        activeDeviceInfo = nil
        connectionState = targetState

        if let logMessage {
            appendLog(direction: .info, summary: logMessage, hex: "")
        }
    }

    private func process(_ effects: [SessionEffect]) {
        let epoch = sessionEpoch
        for effect in effects {
            guard epoch == sessionEpoch else { return }
            switch effect {
            case .sendWireData(let data, let kind, let description):
                do {
                    try transport.send(data)
                } catch TransportError.channelNotOpen {
                    handleUnexpectedDrop(logMessage: "TX error (\(description)): RFCOMM channel is not open.")
                } catch {
                    appendLog(
                        direction: .info,
                        summary: "TX error (\(description)): \(error.localizedDescription)",
                        hex: data.hexString
                    )
                    // Roll back pending optimistic state if a command (not an ACK) failed to transmit.
                    if kind == .command {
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
                let name = session.state.deviceName ?? activeDeviceInfo?.name ?? "WH-1000XM6"
                connectionState = .connected(deviceName: name)
                startBatteryPolling()
                startStabilityTimer()

            case .stateChanged:
                headsetState = session.state
                if let name = headsetState.deviceName, connectionState.isConnected {
                    connectionState = .connected(deviceName: name)
                }

            case .receivedEvent:
                break

            case .linkUnresponsive:
                handleUnexpectedDrop(logMessage: "Link unresponsive: commands went unacknowledged.")

            case .protocolError(let error):
                appendLog(direction: .info, summary: "Protocol: \(error.localizedDescription)", hex: "")

            case .log(let direction, let hex, let summary):
                appendLog(direction: direction, summary: summary, hex: hex)
            }
        }
    }

    // MARK: - Timers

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
            self.failAttempt(
                reason: "\(deviceName) did not respond to MDR V2 handshake.",
                logMessage: "Handshake timed out for \(deviceName)."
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

    private func startConnectDeadline(deviceName: String) {
        let timeout = config.connectTimeoutNanoseconds
        connectDeadlineTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeout)
            guard !Task.isCancelled, let self else { return }
            self.failAttempt(
                reason: "Timed out connecting to \(deviceName).",
                logMessage: "Connect timed out for \(deviceName)."
            )
        }
    }

    private func startStabilityTimer() {
        stabilityTask?.cancel()
        let duration = config.stableConnectionNanoseconds
        stabilityTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled, let self else { return }
            _ = self.reconnectPolicy.handle(.stable)
        }
    }

    func appendLog(direction: LogDirection, summary: String, hex: String) {
        logs.append(ProtocolLogEntry(direction: direction, summary: summary, hex: hex))
        if logs.count > maxLogEntries {
            logs.removeFirst(logs.count - maxLogEntries)
        }
    }
}
