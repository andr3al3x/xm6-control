/// What the connection is doing, as named to the user.
public enum HeadsetStatus: Equatable, Sendable {
    case disconnected
    case connecting
    case handshaking
    case connected
    case failed
    case bluetoothUnavailable

    public init(connectionState: ConnectionState, isBluetoothAvailable: Bool) {
        switch connectionState {
        case .connected: self = .connected
        case .connecting: self = .connecting
        case .handshaking: self = .handshaking
        case .disconnected: self = isBluetoothAvailable ? .disconnected : .bluetoothUnavailable
        case .failed: self = isBluetoothAvailable ? .failed : .bluetoothUnavailable
        }
    }

    public var title: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting…"
        case .handshaking: return "Syncing…"
        case .connected: return "Connected"
        case .failed: return "Connection failed"
        case .bluetoothUnavailable: return "Bluetooth unavailable"
        }
    }
}

/// A headset switch whose value may not have been reported yet.
public enum ReportedToggle: Equatable, Sendable {
    case on
    case off
    case unknown

    public init(_ value: Bool?) {
        switch value {
        case true?: self = .on
        case false?: self = .off
        case nil: self = .unknown
        }
    }

    /// The value to write when the user flips it; `nil` while there is nothing to flip.
    public var toggledValue: Bool? {
        switch self {
        case .on: return false
        case .off: return true
        case .unknown: return nil
        }
    }
}
