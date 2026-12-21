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
    /// Covers everything `BluetoothTransport.connect` does, SDP included.
    public let connectTimeoutNanoseconds: UInt64
    public let stableConnectionNanoseconds: UInt64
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
        connectTimeoutNanoseconds: UInt64 = 10_000_000_000,
        stableConnectionNanoseconds: UInt64 = 30_000_000_000,
        autoConnectOnLaunch: Bool = true,
        observeSystemWake: Bool = true
    ) {
        self.ackTimeoutNanoseconds = ackTimeoutNanoseconds
        self.handshakeTimeoutNanoseconds = handshakeTimeoutNanoseconds
        self.batteryPollIntervalNanoseconds = batteryPollIntervalNanoseconds
        self.reconnectDelaysNanoseconds = reconnectDelaysNanoseconds
        self.connectTimeoutNanoseconds = connectTimeoutNanoseconds
        self.stableConnectionNanoseconds = stableConnectionNanoseconds
        self.autoConnectOnLaunch = autoConnectOnLaunch
        self.observeSystemWake = observeSystemWake
    }
}
