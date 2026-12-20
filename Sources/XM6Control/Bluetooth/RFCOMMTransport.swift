import Foundation
@preconcurrency import IOBluetooth
import XM6Protocol

/// Transport boundary for sending/receiving raw RFCOMM bytes.
@MainActor
public protocol BluetoothTransport: AnyObject {
    var onDataReceived: ((Data) -> Void)? { get set }
    var onDisconnected: ((String?) -> Void)? { get set }

    func pairedDevices() -> [BluetoothDeviceInfo]
    func connect(to device: BluetoothDeviceInfo) async throws
    func disconnect()
    func send(_ data: Data) throws
}

public enum TransportError: Error, LocalizedError {
    case deviceNotFound(String)
    case bluetoothUnavailable
    case rfcommOpenFailed(IOReturn)
    case channelNotOpen
    case payloadTooLarge(Int)
    case writeFailed(IOReturn)

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound(let address):
            return "Bluetooth device \(address) not found in paired devices."
        case .bluetoothUnavailable:
            return "Bluetooth controller is unavailable or powered off."
        case .rfcommOpenFailed(let code):
            return String(
                format: "Failed to open RFCOMM channel (IOReturn 0x%08X). Ensure the headset is powered on and connected.",
                UInt32(bitPattern: code))
        case .channelNotOpen:
            return "RFCOMM channel is not open."
        case .payloadTooLarge(let count):
            return "RFCOMM payload too large (\(count) bytes)."
        case .writeFailed(let code):
            return String(format: "RFCOMM write failed (IOReturn 0x%08X).", UInt32(bitPattern: code))
        }
    }
}

/// Real macOS IOBluetooth RFCOMM transport.
/// All IOBluetooth calls are strictly isolated to `@MainActor` (main thread / main RunLoop).
@MainActor
public final class IOBluetoothRFCOMMTransport: NSObject, BluetoothTransport {
    public var onDataReceived: ((Data) -> Void)?
    public var onDisconnected: ((String?) -> Void)?

    // periphery:ignore - retains active IOBluetoothDevice for the lifetime of the RFCOMM channel
    private var activeDevice: IOBluetoothDevice?
    private var rfcommChannel: IOBluetoothRFCOMMChannel?

    override public init() {
        super.init()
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

        guard let device = IOBluetoothDevice(addressString: deviceInfo.address) else {
            throw TransportError.deviceNotFound(deviceInfo.address)
        }

        // Perform an SDP query to discover the Sony MDR V2 RFCOMM channel dynamically.
        let channelID = resolveRFCOMMChannelID(for: device) ?? SonyBluetoothConstants.defaultRFCOMMChannelID

        var openedChannel: IOBluetoothRFCOMMChannel?
        let status = device.openRFCOMMChannelSync(
            &openedChannel,
            withChannelID: BluetoothRFCOMMChannelID(channelID),
            delegate: self
        )

        guard status == kIOReturnSuccess, let channel = openedChannel else {
            throw TransportError.rfcommOpenFailed(status)
        }

        self.activeDevice = device
        self.rfcommChannel = channel
    }

    public func disconnect() {
        if let channel = rfcommChannel {
            channel.setDelegate(nil)
            channel.close()
        }
        rfcommChannel = nil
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
        let status: IOReturn = mutableBytes.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return kIOReturnBadArgument }
            return channel.writeSync(baseAddress, length: UInt16(rawBuffer.count))
        }

        guard status == kIOReturnSuccess else {
            throw TransportError.writeFailed(status)
        }
    }

    // MARK: - SDP Service Discovery

    private func resolveRFCOMMChannelID(for device: IOBluetoothDevice) -> UInt8? {
        // Trigger a synchronous SDP query so service records are fresh.
        _ = device.performSDPQuery(nil)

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

    private func makeSDPUUID(from uuidString: String) -> IOBluetoothSDPUUID? {
        guard let uuid = UUID(uuidString: uuidString) else { return nil }
        var bytes = uuid.uuid
        return withUnsafeBytes(of: &bytes) { rawBuffer in
            guard let ptr = rawBuffer.baseAddress else { return nil }
            return IOBluetoothSDPUUID(bytes: ptr, length: 16)
        }
    }
}

extension IOBluetoothRFCOMMTransport: IOBluetoothRFCOMMChannelDelegate {
    nonisolated public func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        guard let dataPointer, dataLength > 0 else { return }
        // Copy bytes synchronously before returning from the Obj-C callback.
        let payload = Data(bytes: dataPointer, count: dataLength)
        Task { @MainActor [weak self] in
            self?.onDataReceived?(payload)
        }
    }

    nonisolated public func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.rfcommChannel = nil
            self.activeDevice = nil
            self.onDisconnected?("RFCOMM channel closed by headset.")
        }
    }
}
