import Foundation
@preconcurrency import IOBluetooth

/// Real macOS IOBluetooth RFCOMM transport.
/// All IOBluetooth calls are strictly isolated to `@MainActor` (main thread / main RunLoop).
/// Uses non-blocking `openRFCOMMChannelAsync` + async SDP discovery, and guards every
/// delegate callback against stale channel references while preserving FIFO data order.
@MainActor
public final class IOBluetoothRFCOMMTransport: NSObject, BluetoothTransport {
    public var onDataReceived: ((Data) -> Void)?
    public var onDisconnected: ((String?) -> Void)?
    public var onDeviceConnected: ((String) -> Void)?
    public var onDeviceDisconnected: ((String) -> Void)?

    // periphery:ignore - retains active IOBluetoothDevice for the lifetime of the RFCOMM channel
    private var activeDevice: IOBluetoothDevice?
    private var rfcommChannel: IOBluetoothRFCOMMChannel?
    private var openingChannel: IOBluetoothRFCOMMChannel?
    private var openContinuation: CheckedContinuation<IOBluetoothRFCOMMChannel, Error>?
    private var sdpContinuation: CheckedContinuation<Void, Never>?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    /// Identifies the current attempt, so a late cancellation handler cannot cancel a newer one.
    private var generation = 0

    override public init() {
        super.init()
        IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(deviceDidConnect(_:device:)))
    }

    public var isBluetoothAvailable: Bool {
        guard let controller = IOBluetoothHostController.default() else { return false }
        return controller.powerState != kBluetoothHCIPowerStateOFF
    }

    public func pairedDevices() -> [BluetoothDeviceInfo] {
        guard let rawDevices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return []
        }

        return
            rawDevices
            .compactMap { device -> BluetoothDeviceInfo? in
                guard let address = device.addressString, !address.isEmpty else { return nil }
                let name = device.nameOrAddress ?? address
                return BluetoothDeviceInfo(
                    id: address,
                    name: name,
                    address: address,
                    isConnected: device.isConnected()
                )
            }
            .sorted { lhs, rhs in
                if lhs.isLikelyXM6 != rhs.isLikelyXM6 { return lhs.isLikelyXM6 }
                if lhs.isLikelySonyHeadset != rhs.isLikelySonyHeadset { return lhs.isLikelySonyHeadset }
                if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    public func connect(to deviceInfo: BluetoothDeviceInfo) async throws {
        disconnect()

        guard isBluetoothAvailable else { throw TransportError.bluetoothUnavailable }
        guard let device = IOBluetoothDevice(addressString: deviceInfo.address) else {
            throw TransportError.deviceNotFound(deviceInfo.address)
        }

        self.activeDevice = device
        // Covers a link that was up before connect notifications were registered.
        if device.isConnected() {
            observeDisconnect(of: device)
        }

        let channel = try await openControlChannel(on: device)

        // The open completion already assigned the channel; it may have been closed or cancelled since.
        guard !Task.isCancelled else {
            close(channel)
            throw CancellationError()
        }
        guard rfcommChannel === channel else { throw TransportError.channelNotOpen }
    }

    /// A cached SDP channel number can be out of date, so its failure earns one fresh query.
    private func openControlChannel(on device: IOBluetoothDevice) async throws -> IOBluetoothRFCOMMChannel {
        if let cached = cachedRFCOMMChannelID(for: device) {
            do {
                return try await openChannelAsync(on: device, channelID: cached)
            } catch TransportError.rfcommOpenFailed {
                try Task.checkCancellation()
            }
        }

        await performAsyncSDPQuery(for: device)
        try Task.checkCancellation()
        let channelID = cachedRFCOMMChannelID(for: device) ?? SonyBluetoothConstants.defaultRFCOMMChannelID
        return try await openChannelAsync(on: device, channelID: channelID)
    }

    public func disconnect() {
        generation += 1
        cancelPendingOpen(with: TransportError.cancelled)
        finishPendingSDP()

        if let channel = rfcommChannel {
            close(channel)
        }
        activeDevice = nil
    }

    public func send(_ data: Data) throws {
        guard let channel = rfcommChannel, channel.isOpen() else {
            throw TransportError.channelNotOpen
        }
        guard data.count <= Int(UInt16.max) else {
            throw TransportError.payloadTooLarge(data.count)
        }

        var mutableBytes = [UInt8](data)
        let mtu = max(Int(channel.getMTU()), 1)
        let status: IOReturn = mutableBytes.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return kIOReturnBadArgument }
            for offset in stride(from: 0, to: rawBuffer.count, by: mtu) {
                let length = UInt16(min(mtu, rawBuffer.count - offset))
                let chunkStatus = channel.writeSync(baseAddress + offset, length: length)
                guard chunkStatus == kIOReturnSuccess else { return chunkStatus }
            }
            return kIOReturnSuccess
        }

        guard status == kIOReturnSuccess else {
            throw TransportError.writeFailed(status)
        }
    }

    private func close(_ channel: IOBluetoothRFCOMMChannel) {
        channel.setDelegate(nil)
        channel.close()
        if rfcommChannel === channel {
            rfcommChannel = nil
        }
    }

    // MARK: - Non-Blocking Open & SDP

    private func openChannelAsync(on device: IOBluetoothDevice, channelID: UInt8) async throws -> IOBluetoothRFCOMMChannel {
        let attempt = generation
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var candidateChannel: IOBluetoothRFCOMMChannel?
                let status = device.openRFCOMMChannelAsync(
                    &candidateChannel,
                    withChannelID: BluetoothRFCOMMChannelID(channelID),
                    delegate: self
                )

                guard status == kIOReturnSuccess, let channel = candidateChannel else {
                    continuation.resume(throwing: TransportError.rfcommOpenFailed(status))
                    return
                }

                if channel.isOpen() {
                    self.rfcommChannel = channel
                    continuation.resume(returning: channel)
                    return
                }

                self.openingChannel = channel
                self.openContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.generation == attempt else { return }
                self?.cancelPendingOpen(with: TransportError.cancelled)
            }
        }
    }

    private func cancelPendingOpen(with error: Error) {
        // The delegate stays set so that a late open completion still arrives and closes the channel.
        if let opening = openingChannel {
            opening.close()
            openingChannel = nil
        }
        if let continuation = openContinuation {
            openContinuation = nil
            continuation.resume(throwing: error)
        }
    }

    private func cachedRFCOMMChannelID(for device: IOBluetoothDevice) -> UInt8? {
        for uuidString in SonyBluetoothConstants.candidateServiceUUIDs {
            guard let sdpUUID = makeSDPUUID(from: uuidString),
                let serviceRecord = device.getServiceRecord(for: sdpUUID)
            else {
                continue
            }

            var channelID: BluetoothRFCOMMChannelID = 0
            if serviceRecord.getRFCOMMChannelID(&channelID) == kIOReturnSuccess, channelID > 0 {
                return UInt8(channelID)
            }
        }
        return nil
    }

    private func performAsyncSDPQuery(for device: IOBluetoothDevice) async {
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.finishPendingSDP()
        }
        defer { timeoutTask.cancel() }

        let attempt = generation
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.sdpContinuation = continuation
                let status = device.performSDPQuery(self)
                if status != kIOReturnSuccess {
                    self.finishPendingSDP()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.generation == attempt else { return }
                self?.finishPendingSDP()
            }
        }
    }

    private func finishPendingSDP() {
        if let continuation = sdpContinuation {
            sdpContinuation = nil
            continuation.resume()
        }
    }

    @objc private func sdpQueryComplete(_: IOBluetoothDevice!, status _: IOReturn) {
        finishPendingSDP()
    }

    private func makeSDPUUID(from uuidString: String) -> IOBluetoothSDPUUID? {
        guard let uuid = UUID(uuidString: uuidString) else { return nil }
        var bytes = uuid.uuid
        return withUnsafeBytes(of: &bytes) { rawBuffer in
            guard let ptr = rawBuffer.baseAddress else { return nil }
            return IOBluetoothSDPUUID(bytes: ptr, length: 16)
        }
    }

    // MARK: - Main-Actor Delegate Handlers

    private func handleOpenComplete(channel: IOBluetoothRFCOMMChannel, status: IOReturn) {
        guard channel === openingChannel, let continuation = openContinuation else {
            if channel !== rfcommChannel {
                close(channel)
            }
            return
        }
        openingChannel = nil
        openContinuation = nil

        if status == kIOReturnSuccess {
            rfcommChannel = channel
            continuation.resume(returning: channel)
        } else {
            channel.setDelegate(nil)
            continuation.resume(throwing: TransportError.rfcommOpenFailed(status))
        }
    }

    private func handleChannelData(channelID: ObjectIdentifier, payload: Data) {
        guard let channel = rfcommChannel, ObjectIdentifier(channel) == channelID else { return }
        onDataReceived?(payload)
    }

    private func handleChannelClosed(channelID: ObjectIdentifier) {
        if let opening = openingChannel, ObjectIdentifier(opening) == channelID {
            cancelPendingOpen(with: TransportError.rfcommOpenFailed(kIOReturnNotOpen))
            return
        }
        guard let channel = rfcommChannel, ObjectIdentifier(channel) == channelID else { return }
        rfcommChannel = nil
        activeDevice = nil
        onDisconnected?("RFCOMM channel closed by headset.")
    }
}

extension IOBluetoothRFCOMMTransport: IOBluetoothRFCOMMChannelDelegate {
    nonisolated public func rfcommChannelOpenComplete(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        status error: IOReturn
    ) {
        guard let rfcommChannel else { return }
        nonisolated(unsafe) let channel = rfcommChannel
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                handleOpenComplete(channel: channel, status: error)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleOpenComplete(channel: channel, status: error)
                }
            }
        }
    }

    nonisolated public func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        guard let rfcommChannel, let dataPointer, dataLength > 0 else { return }
        let channelID = ObjectIdentifier(rfcommChannel)
        // Copy bytes synchronously before returning from the Obj-C callback.
        let payload = Data(bytes: dataPointer, count: dataLength)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                handleChannelData(channelID: channelID, payload: payload)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleChannelData(channelID: channelID, payload: payload)
                }
            }
        }
    }

    nonisolated public func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        guard let rfcommChannel else { return }
        let channelID = ObjectIdentifier(rfcommChannel)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                handleChannelClosed(channelID: channelID)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleChannelClosed(channelID: channelID)
                }
            }
        }
    }
}

// MARK: - Device Link Notifications

extension IOBluetoothRFCOMMTransport {
    private func observeDisconnect(of device: IOBluetoothDevice) {
        guard let address = device.addressString, disconnectNotifications[address] == nil else { return }
        disconnectNotifications[address] = device.register(
            forDisconnectNotification: self, selector: #selector(deviceDidDisconnect(_:device:)))
    }

    private func handleDeviceConnected(_ device: IOBluetoothDevice) {
        guard let address = device.addressString else { return }
        observeDisconnect(of: device)
        onDeviceConnected?(address)
    }

    private func handleDeviceDisconnected(_ device: IOBluetoothDevice) {
        guard let address = device.addressString else { return }
        disconnectNotifications.removeValue(forKey: address)?.unregister()
        onDeviceDisconnected?(address)
    }

    @objc nonisolated private func deviceDidConnect(_: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        nonisolated(unsafe) let device = device
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                handleDeviceConnected(device)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleDeviceConnected(device)
                }
            }
        }
    }

    @objc nonisolated private func deviceDidDisconnect(_: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        nonisolated(unsafe) let device = device
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                handleDeviceDisconnected(device)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleDeviceDisconnected(device)
                }
            }
        }
    }
}
