import Foundation
import XM6AppCore
import XM6Protocol

@MainActor
final class FakeBluetoothTransport: BluetoothTransport {
    var onDataReceived: ((Data) -> Void)?
    var onDisconnected: ((String?) -> Void)?
    var onDeviceConnected: ((String) -> Void)?
    var onDeviceDisconnected: ((String) -> Void)?

    var isBluetoothAvailable = true
    /// `connect` then stays suspended until `completeConnect` is called, cancelled or not.
    var suspendsConnect = false
    private(set) var isOpen = false
    private var pendingConnect: CheckedContinuation<Void, Never>?

    var devices: [BluetoothDeviceInfo]
    var connectError: Error?
    var sendError: Error?
    var onSend: ((Data) -> Void)?

    private(set) var sentFrames: [Data] = []
    private(set) var connectCalls: [BluetoothDeviceInfo] = []
    private(set) var disconnectCount = 0

    private var rxSequence: UInt8 = 0

    init(devices: [BluetoothDeviceInfo] = []) {
        self.devices = devices
    }

    func pairedDevices() -> [BluetoothDeviceInfo] {
        devices
    }

    func connect(to device: BluetoothDeviceInfo) async throws {
        connectCalls.append(device)
        if !isBluetoothAvailable {
            throw TransportError.bluetoothUnavailable
        }
        if let connectError {
            throw connectError
        }
        if suspendsConnect {
            await withCheckedContinuation { pendingConnect = $0 }
        }
        isOpen = true
    }

    func completeConnect() {
        pendingConnect?.resume()
        pendingConnect = nil
    }

    func disconnect() {
        disconnectCount += 1
        isOpen = false
    }

    func send(_ data: Data) throws {
        if let sendError {
            throw sendError
        }
        sentFrames.append(data)
        onSend?(data)
    }

    func simulateIncomingPayload(_ payload: Data, dataType: MDRDataType = .dataMdr) {
        let frame = MDRFrame(dataType: dataType, sequenceNumber: rxSequence, payload: payload)
        rxSequence ^= 0x01
        onDataReceived?(frame.encode())
    }

    func simulateAck(forReceivedSequence sequenceNumber: UInt8) {
        let ack = MDRFrame.ack(forReceivedSequence: sequenceNumber)
        onDataReceived?(ack.encode())
    }

    func simulateDisconnect(reason: String? = nil) {
        onDisconnected?(reason)
    }
}
