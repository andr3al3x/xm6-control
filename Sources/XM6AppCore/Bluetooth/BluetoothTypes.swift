import Foundation

/// Known Sony MDR V2 / WH-1000XM6 Bluetooth RFCOMM service UUIDs.
public enum SonyBluetoothConstants {
    /// Primary XM6 MDR V2 service UUID observed on macOS IOBluetooth.
    public static let xm6ServiceUUID = "956C7B26-D49A-4BA8-B03F-B17D393CB6E2"
    /// Alternate Sony MDR V2 service UUID.
    public static let mdrV2ServiceUUID = "956C7B26-B496-4447-AD7B-3A47900D8C86"
    /// Broader Sony MDR service UUID container.
    public static let mdrLegacyServiceUUID = "96CC203E-5068-46AD-B32D-E316F5E069BA"

    public static let candidateServiceUUIDs: [String] = [
        xm6ServiceUUID,
        mdrV2ServiceUUID,
        mdrLegacyServiceUUID,
    ]

    /// Standard RFCOMM channel for WH-1000XM6 control stream when SDP omits or differs.
    public static let defaultRFCOMMChannelID: UInt8 = 9
}

/// Represents a paired Bluetooth device candidate.
public struct BluetoothDeviceInfo: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let address: String
    public let isConnected: Bool

    public init(id: String, name: String, address: String, isConnected: Bool) {
        self.id = id
        self.name = name
        self.address = address
        self.isConnected = isConnected
    }

    /// Heuristic match for Sony WH-1000XM6 (or compatible Sony MDR V2 headphones).
    public var isLikelyXM6: Bool {
        let upper = name.uppercased()
        return upper.contains("XM6") || upper.contains("WH-1000XM6") || upper.contains("YY2984")
    }

    public var isLikelySonyHeadset: Bool {
        let upper = name.uppercased()
        return isLikelyXM6
            || upper.contains("WH-1000X")
            || upper.contains("WF-1000X")
            || upper.contains("ULT WEAR")
            || upper.contains("SONY")
    }
}

/// Connection lifecycle for the headset session.
public enum ConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(deviceName: String)
    case handshaking(deviceName: String)
    case connected(deviceName: String)
    case failed(reason: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .connecting, .handshaking: return true
        default: return false
        }
    }
}

/// Transport boundary for sending/receiving raw RFCOMM bytes.
@MainActor
public protocol BluetoothTransport: AnyObject {
    var onDataReceived: ((Data) -> Void)? { get set }
    var onDisconnected: ((String?) -> Void)? { get set }
    /// A paired device's baseband link came up or went down, identified by `BluetoothDeviceInfo.id`.
    var onDeviceConnected: ((String) -> Void)? { get set }
    var onDeviceDisconnected: ((String) -> Void)? { get set }
    var isBluetoothAvailable: Bool { get }

    func pairedDevices() -> [BluetoothDeviceInfo]
    func connect(to device: BluetoothDeviceInfo) async throws
    func disconnect()
    func send(_ data: Data) throws
}

public enum TransportError: Error, Equatable, LocalizedError, Sendable {
    case deviceNotFound(String)
    case bluetoothUnavailable
    case rfcommOpenFailed(Int32)
    case cancelled
    case channelNotOpen
    case payloadTooLarge(Int)
    case writeFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound(let address):
            return "Bluetooth device \(address) not found in paired devices."
        case .bluetoothUnavailable:
            return "Bluetooth controller is unavailable or powered off."
        case .rfcommOpenFailed(let code):
            return String(
                format: "Failed to open RFCOMM channel (IOReturn 0x%08X). Ensure the headset is powered on and connected.",
                UInt32(bitPattern: code)
            )
        case .cancelled:
            return "Bluetooth connection attempt was cancelled."
        case .channelNotOpen:
            return "RFCOMM channel is not open."
        case .payloadTooLarge(let count):
            return "RFCOMM payload too large (\(count) bytes)."
        case .writeFailed(let code):
            return String(format: "RFCOMM write failed (IOReturn 0x%08X).", UInt32(bitPattern: code))
        }
    }
}
