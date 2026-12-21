import Foundation
import Testing
import XM6AppCore
import XM6Protocol

@Suite("Headset reconnect behaviour")
@MainActor
struct HeadsetReconnectTests {
    private static let device = BluetoothDeviceInfo(
        id: "aa-bb-cc-dd-ee-ff",
        name: "WH-1000XM6",
        address: "AA:BB:CC:DD:EE:FF",
        isConnected: true
    )

    private static let protocolInfoPayload = Data([0x01, 0x00, 0x00, 0x00, 0x02, 0x00])

    private static func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    private static func sleep(milliseconds: UInt64) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    private static func commands(_ transport: FakeBluetoothTransport) -> [MDRFrame] {
        transport.sentFrames.compactMap { try? MDRFrame.decode($0) }.filter { $0.dataType != .ack }
    }

    private static func ackAll(_ transport: FakeBluetoothTransport) {
        var acked = -1
        while commands(transport).count - 1 > acked, let last = commands(transport).last {
            acked = commands(transport).count - 1
            transport.simulateAck(forReceivedSequence: last.sequenceNumber)
        }
    }

    private static func completeHandshake(_ transport: FakeBluetoothTransport, _ connection: HeadsetConnection) async {
        _ = await waitUntil { connection.connectionState == .handshaking(deviceName: device.name) }
        transport.simulateIncomingPayload(protocolInfoPayload)
    }

    private static func connected(
        delaysMilliseconds: [UInt64] = [20]
    ) async -> (FakeBluetoothTransport, HeadsetConnection) {
        let transport = FakeBluetoothTransport(devices: [device])
        let connection = HeadsetConnection(
            transport: transport,
            config: HeadsetConnectionConfig(
                ackTimeoutNanoseconds: 500_000_000,
                reconnectDelaysNanoseconds: delaysMilliseconds.map { $0 * 1_000_000 },
                autoConnectOnLaunch: false,
                observeSystemWake: false
            )
        )
        connection.connect(to: device)
        await completeHandshake(transport, connection)
        return (transport, connection)
    }

    @Test("A wake with a retry pending leaves the session it opens alone")
    func wakeCancelsPendingRetry() async {
        let (transport, connection) = await Self.connected(delaysMilliseconds: [200])
        defer { connection.disconnect() }

        transport.simulateDisconnect()
        connection.systemDidWake()
        #expect(await Self.waitUntil { transport.connectCalls.count == 2 })
        await Self.completeHandshake(transport, connection)
        await Self.sleep(milliseconds: 300)

        #expect(transport.connectCalls.count == 2)
        #expect(connection.connectionState.isConnected)
    }

    @Test("A device missing from the paired list counts as a failed attempt and is retried")
    func missingDeviceIsRetried() async {
        let (transport, connection) = await Self.connected(delaysMilliseconds: [30, 300])
        defer { connection.disconnect() }

        transport.devices = []
        transport.simulateDisconnect()
        let failed = await Self.waitUntil {
            if case .failed = connection.connectionState { return true }
            return false
        }
        transport.devices = [Self.device]

        #expect(failed)
        #expect(await Self.waitUntil { transport.connectCalls.count == 2 })
    }

    @Test("A connection that drops before it is stable does not restart the backoff")
    func unstableConnectionKeepsBackingOff() async {
        let (transport, connection) = await Self.connected(delaysMilliseconds: [10, 600])
        defer { connection.disconnect() }

        transport.simulateDisconnect()
        _ = await Self.waitUntil { transport.connectCalls.count == 2 }
        await Self.completeHandshake(transport, connection)
        transport.simulateDisconnect()
        await Self.sleep(milliseconds: 150)

        #expect(transport.connectCalls.count == 2)
    }

    @Test("A send on a closed channel is treated as an unexpected drop")
    func closedChannelOnSendReconnects() async {
        let (transport, connection) = await Self.connected()
        defer { connection.disconnect() }
        Self.ackAll(transport)

        transport.sendError = TransportError.channelNotOpen
        connection.sendCommands([.setDSEE(true)])

        #expect(connection.connectionState == .disconnected)
        transport.sendError = nil
        #expect(await Self.waitUntil { transport.connectCalls.count == 2 })
    }

    @Test("Choosing a noise control mode cancels a pending ambient level change")
    func noiseControlCancelsAmbientDebounce() async {
        let (transport, connection) = await Self.connected()
        let viewModel = HeadsetViewModel(connection: connection, launchAtLoginManager: FakeLaunchAtLoginManager())
        defer { connection.disconnect() }
        Self.ackAll(transport)

        viewModel.setAmbientLevel(5)
        viewModel.setNoiseControl(.off)
        Self.ackAll(transport)
        await Self.sleep(milliseconds: 250)

        #expect(viewModel.headsetState.noiseControl == .off)
    }

    @Test("No device is selected when no paired device looks like a supported headset")
    func unsupportedDevicesAreNotSelected() {
        let keyboard = BluetoothDeviceInfo(id: "k", name: "Magic Keyboard", address: "k", isConnected: true)
        let connection = HeadsetConnection(
            transport: FakeBluetoothTransport(devices: [keyboard]),
            config: HeadsetConnectionConfig(autoConnectOnLaunch: false, observeSystemWake: false)
        )

        #expect(connection.selectedDevice == nil)
        #expect(connection.pairedDevices == [keyboard])
    }

    @Test("Refreshing replaces the selected device with its current value")
    func refreshUpdatesSelectedDevice() {
        let transport = FakeBluetoothTransport(devices: [Self.device])
        let connection = HeadsetConnection(
            transport: transport,
            config: HeadsetConnectionConfig(autoConnectOnLaunch: false, observeSystemWake: false)
        )
        let off = BluetoothDeviceInfo(
            id: Self.device.id, name: Self.device.name, address: Self.device.address, isConnected: false)

        transport.devices = [off]
        connection.refreshPairedDevices()

        #expect(connection.selectedDevice == off)
    }
}
