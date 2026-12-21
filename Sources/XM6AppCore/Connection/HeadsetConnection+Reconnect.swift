import AppKit
import Combine
import Foundation

/// Feeds events about the target headset to `ReconnectPolicy` and carries out its retries.
extension HeadsetConnection {
    /// Wake is observed from `NSWorkspace`; this is also where it can be injected.
    public func systemDidWake() {
        guard isIdle else { return }
        apply(reconnectPolicy.handle(.woke))
    }

    /// The last headset an attempt was made to, else a selected supported one.
    private var targetDevice: BluetoothDeviceInfo? {
        if let lastAttemptedDevice { return lastAttemptedDevice }
        return selectedDevice.flatMap { $0.isLikelySonyHeadset ? $0 : nil }
    }

    private var isIdle: Bool {
        !connectionState.isConnected && !connectionState.isBusy
    }

    func stopReconnecting() {
        refreshPairedDevices()
        let targetIsLinked = pairedDevices.first { $0.id == targetDevice?.id }?.isConnected ?? false
        // A cancelled attempt may still bring the link up, so it does not count as absent.
        _ = reconnectPolicy.handle(.userDisconnected(headsetPresent: !isIdle || targetIsLinked))
        cancelRetry()
    }

    func deviceConnected(id: String) {
        refreshPairedDevices()
        guard id == targetDevice?.id, isIdle else { return }
        let decision = reconnectPolicy.handle(.deviceAppeared)
        // `.wait` here means a retry is already scheduled, so there is no waiting to report.
        if decision != .wait {
            apply(decision)
        }
    }

    func deviceDisconnected(id: String) {
        refreshPairedDevices()
        guard id == targetDevice?.id else { return }
        _ = reconnectPolicy.handle(.deviceDisappeared)
    }

    func handleUnexpectedDrop(logMessage: String) {
        guard !isIdle else { return }
        tearDownConnection(targetState: .disconnected, logMessage: logMessage)
        apply(reconnectPolicy.handle(.dropped))
    }

    func failAttempt(reason: String, logMessage: String) {
        tearDownConnection(targetState: .failed(reason: reason), logMessage: logMessage)
        apply(reconnectPolicy.handle(.attemptFailed))
    }

    func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    private func apply(_ decision: ReconnectPolicy.Decision) {
        guard let target = targetDevice else { return }
        guard case .retry(let delay) = decision else {
            if decision == .wait {
                appendLog(direction: .info, summary: "Waiting for \(target.name) to connect.", hex: "")
            }
            return
        }

        if delay > 0 {
            let seconds = Double(delay) / 1_000_000_000
            appendLog(
                direction: .info,
                summary: String(
                    format: "Auto-reconnect #%d to %@ in %.1fs", reconnectPolicy.attempt, target.name, seconds),
                hex: ""
            )
        }

        cancelRetry()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.retry(target)
        }
    }

    private func retry(_ target: BluetoothDeviceInfo) {
        guard isIdle else { return }
        refreshPairedDevices()
        if let refreshed = pairedDevices.first(where: { $0.id == target.id }) {
            startConnectionAttempt(to: refreshed)
        } else {
            let error: TransportError =
                transport.isBluetoothAvailable ? .deviceNotFound(target.address) : .bluetoothUnavailable
            failAttempt(reason: error.localizedDescription, logMessage: error.localizedDescription)
        }
    }

    func observeWakeNotifications() {
        wakeCancellable = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.systemDidWake()
            }
    }
}
