import Foundation
import Testing
import XM6AppCore
import XM6Protocol

@Suite("Headset link events and connect deadline")
@MainActor
struct HeadsetLinkTests {
    private static func device(isConnected: Bool) -> BluetoothDeviceInfo {
        BluetoothDeviceInfo(
            id: "aa-bb-cc-dd-ee-ff", name: "WH-1000XM6", address: "AA:BB:CC:DD:EE:FF", isConnected: isConnected)
    }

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

    private static func connection(
        _ transport: FakeBluetoothTransport,
        delaysMilliseconds: [UInt64] = [20],
        connectTimeoutMilliseconds: UInt64 = 1_000,
        stableMilliseconds: UInt64 = 30_000,
        autoConnectOnLaunch: Bool = false
    ) -> HeadsetConnection {
        HeadsetConnection(
            transport: transport,
            config: HeadsetConnectionConfig(
                reconnectDelaysNanoseconds: delaysMilliseconds.map { $0 * 1_000_000 },
                connectTimeoutNanoseconds: connectTimeoutMilliseconds * 1_000_000,
                stableConnectionNanoseconds: stableMilliseconds * 1_000_000,
                autoConnectOnLaunch: autoConnectOnLaunch,
                observeSystemWake: false
            )
        )
    }

    private static func isFailed(_ connection: HeadsetConnection) -> Bool {
        if case .failed = connection.connectionState { return true }
        return false
    }

    @Test("A headset switched on after launch is connected when its link comes up")
    func linkUpAfterLaunchConnects() async {
        let transport = FakeBluetoothTransport(devices: [Self.device(isConnected: false)])
        let connection = Self.connection(transport, autoConnectOnLaunch: true)
        defer { connection.disconnect() }

        transport.devices = [Self.device(isConnected: true)]
        transport.onDeviceConnected?(Self.device(isConnected: true).id)

        #expect(await Self.waitUntil { transport.connectCalls == [Self.device(isConnected: true)] })
    }

    @Test("Another device's link coming up does not start an attempt")
    func otherDeviceLinkIsIgnored() async {
        let speaker = BluetoothDeviceInfo(id: "s", name: "Speaker", address: "s", isConnected: true)
        let transport = FakeBluetoothTransport(devices: [Self.device(isConnected: false), speaker])
        let connection = Self.connection(transport)
        defer { connection.disconnect() }

        transport.onDeviceConnected?(speaker.id)
        await Self.sleep(milliseconds: 50)

        #expect(transport.connectCalls.isEmpty)
    }

    @Test("The headset's link coming up during a connect does not start another attempt")
    func linkUpDuringConnectIsIgnored() async {
        let device = Self.device(isConnected: true)
        let transport = FakeBluetoothTransport(devices: [device])
        transport.suspendsConnect = true
        // With no backoff retry to replace it, a retry queued by the link-up would outlive the attempt.
        let connection = Self.connection(transport, delaysMilliseconds: [])
        defer {
            connection.disconnect()
            transport.completeConnect()
        }
        connection.connect(to: device)
        _ = await Self.waitUntil { transport.connectCalls.count == 1 }

        transport.onDeviceConnected?(device.id)
        transport.simulateDisconnect()
        await Self.sleep(milliseconds: 50)

        #expect(transport.connectCalls.count == 1)
    }

    @Test("After a user disconnect the headset is reconnected only once it leaves and returns")
    func userDisconnectThenLeaveAndReturn() async {
        let device = Self.device(isConnected: true)
        let transport = FakeBluetoothTransport(devices: [device])
        let connection = Self.connection(transport)
        defer { connection.disconnect() }
        connection.connect(to: device)
        _ = await Self.waitUntil { transport.connectCalls.count == 1 }
        connection.disconnect()

        transport.onDeviceConnected?(device.id)
        await Self.sleep(milliseconds: 50)
        #expect(transport.connectCalls.count == 1)

        transport.onDeviceDisconnected?(device.id)
        transport.onDeviceConnected?(device.id)
        #expect(await Self.waitUntil { transport.connectCalls.count == 2 })
    }

    @Test("A connect past its deadline fails, retries, and leaves no late channel open")
    func connectDeadlineFailsAndRetries() async {
        let transport = FakeBluetoothTransport(devices: [Self.device(isConnected: true)])
        transport.suspendsConnect = true
        let connection = Self.connection(transport, delaysMilliseconds: [200], connectTimeoutMilliseconds: 20)
        defer { connection.disconnect() }

        connection.connect(to: Self.device(isConnected: true))
        #expect(await Self.waitUntil { Self.isFailed(connection) })
        transport.completeConnect()
        await Self.sleep(milliseconds: 20)

        #expect(!transport.isOpen)
        #expect(transport.sentFrames.isEmpty)
        #expect(Self.isFailed(connection))
        #expect(await Self.waitUntil { transport.connectCalls.count == 2 })
        connection.disconnect()
        transport.completeConnect()
    }

    @Test("Disconnect cancels a connecting attempt and closes a late channel")
    func disconnectCancelsConnecting() async {
        let transport = FakeBluetoothTransport(devices: [Self.device(isConnected: true)])
        transport.suspendsConnect = true
        let connection = Self.connection(transport)
        connection.connect(to: Self.device(isConnected: true))
        _ = await Self.waitUntil { transport.connectCalls.count == 1 }

        connection.disconnect()
        transport.completeConnect()
        await Self.sleep(milliseconds: 50)

        #expect(connection.connectionState == .disconnected)
        #expect(!transport.isOpen)
        #expect(transport.sentFrames.isEmpty)
        #expect(transport.connectCalls.count == 1)
    }

    @Test("A handshake reply delivered before connect returns leaves the session connected")
    func replyBeforeConnectReturns() async {
        let transport = FakeBluetoothTransport(devices: [Self.device(isConnected: true)])
        transport.suspendsConnect = true
        let connection = Self.connection(transport)
        defer { connection.disconnect() }
        connection.connect(to: Self.device(isConnected: true))
        _ = await Self.waitUntil { transport.connectCalls.count == 1 }

        transport.simulateIncomingPayload(Self.protocolInfoPayload)
        transport.completeConnect()
        await Self.sleep(milliseconds: 20)

        #expect(connection.connectionState.isConnected)
    }

    @Test("A connection that stays up for the stable time restarts the backoff")
    func stableConnectionRestartsBackoff() async {
        let device = Self.device(isConnected: true)
        let transport = FakeBluetoothTransport(devices: [device])
        let connection = Self.connection(transport, delaysMilliseconds: [10, 5_000], stableMilliseconds: 30)
        defer { connection.disconnect() }
        connection.connect(to: device)
        for attempt in 1...2 {
            _ = await Self.waitUntil {
                transport.connectCalls.count == attempt
                    && connection.connectionState == .handshaking(deviceName: device.name)
            }
            transport.simulateIncomingPayload(Self.protocolInfoPayload)
            await Self.sleep(milliseconds: 60)
            transport.simulateDisconnect()
        }

        #expect(await Self.waitUntil { transport.connectCalls.count == 3 })
    }

    @Test("Bluetooth being off is reported as such when a retry cannot find the device")
    func bluetoothOffIsReported() async {
        let device = Self.device(isConnected: true)
        let transport = FakeBluetoothTransport(devices: [device])
        let connection = Self.connection(transport)
        defer { connection.disconnect() }
        connection.connect(to: device)
        _ = await Self.waitUntil { connection.connectionState == .handshaking(deviceName: device.name) }

        transport.isBluetoothAvailable = false
        transport.devices = []
        transport.simulateDisconnect()

        let reason = TransportError.bluetoothUnavailable.localizedDescription
        #expect(await Self.waitUntil { connection.connectionState == .failed(reason: reason) })
    }

    @Test("A login item awaiting approval is exposed to the UI")
    func loginItemApprovalIsExposed() {
        let manager = FakeLaunchAtLoginManager()
        let viewModel = HeadsetViewModel(
            connection: Self.connection(FakeBluetoothTransport()), launchAtLoginManager: manager)

        manager.requiresApproval = true
        viewModel.refreshLaunchAtLoginStatus()

        #expect(viewModel.launchAtLoginRequiresApproval)
    }
}
