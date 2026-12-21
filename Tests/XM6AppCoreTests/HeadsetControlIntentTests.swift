import Foundation
import Testing
import XM6AppCore
import XM6Protocol

@Suite("Headset control intents and link loss")
@MainActor
struct HeadsetControlIntentTests {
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

    private static func connect(
        ackTimeoutNanoseconds: UInt64 = 500_000_000
    ) async -> (FakeBluetoothTransport, HeadsetConnection) {
        let transport = FakeBluetoothTransport(devices: [device])
        let connection = HeadsetConnection(
            transport: transport,
            config: HeadsetConnectionConfig(
                ackTimeoutNanoseconds: ackTimeoutNanoseconds,
                reconnectDelaysNanoseconds: [20_000_000],
                autoConnectOnLaunch: false,
                observeSystemWake: false
            )
        )
        connection.connect(to: device)
        _ = await waitUntil { connection.connectionState == .handshaking(deviceName: device.name) }
        transport.simulateIncomingPayload(protocolInfoPayload)
        return (transport, connection)
    }

    @Test("Selecting a custom preset selects it and reads EQ back without writing bands")
    func customPresetSelectionDoesNotWriteBands() async {
        let (transport, connection) = await Self.connect()
        let viewModel = HeadsetViewModel(connection: connection, launchAtLoginManager: FakeLaunchAtLoginManager())
        defer { connection.disconnect() }
        Self.ackAll(transport)
        transport.simulateIncomingPayload(Data([0x57, 0x00, 0x00, 10] + Array(repeating: UInt8(9), count: 10)))
        let before = Self.commands(transport).count

        viewModel.setEqualizerPreset(.custom2)
        Self.ackAll(transport)

        #expect(
            Self.commands(transport).dropFirst(before).map(\.payload)
                == [Data([0x58, 0x00, 0xA2, 0x00]), Data([0x56, 0x00])]
        )
    }

    @Test("Band edit on a built-in preset writes to Manual")
    func bandEditOnBuiltInPresetWritesManual() async throws {
        let (transport, connection) = await Self.connect()
        let viewModel = HeadsetViewModel(connection: connection, launchAtLoginManager: FakeLaunchAtLoginManager())
        defer { connection.disconnect() }
        Self.ackAll(transport)
        transport.simulateIncomingPayload(Data([0x57, 0x00, 0x00, 10] + Array(repeating: UInt8(6), count: 10)))
        let before = Self.commands(transport).count

        viewModel.setEqualizerBand(index: 0, gain: 3)

        let write = try #require(Self.commands(transport).dropFirst(before).first)
        #expect(write.payload.prefix(4) == Data([0x58, 0x00, 0xA0, 0x0A]))
    }

    @Test("Curated profile on a built-in preset writes to Custom 1")
    func curatedProfileOnBuiltInPresetWritesCustom1() async throws {
        let (transport, connection) = await Self.connect()
        let viewModel = HeadsetViewModel(connection: connection, launchAtLoginManager: FakeLaunchAtLoginManager())
        defer { connection.disconnect() }
        Self.ackAll(transport)
        transport.simulateIncomingPayload(Data([0x57, 0x00, 0x00, 10] + Array(repeating: UInt8(6), count: 10)))
        let before = Self.commands(transport).count
        let profile = try #require(CuratedEQProfile.xm6Profiles.first)

        viewModel.applyCuratedEQProfile(profile)

        let write = try #require(Self.commands(transport).dropFirst(before).first)
        #expect(write.payload.prefix(4) == Data([0x58, 0x00, 0xA1, 0x0A]))
    }

    @Test("Band edit is ignored while the current curve is unknown")
    func bandEditWithUnknownCurveSendsNothing() async {
        let (transport, connection) = await Self.connect()
        let viewModel = HeadsetViewModel(connection: connection, launchAtLoginManager: FakeLaunchAtLoginManager())
        defer { connection.disconnect() }
        Self.ackAll(transport)
        let before = Self.commands(transport).count

        viewModel.setEqualizerBand(index: 0, gain: 3)

        #expect(Self.commands(transport).count == before)
    }

    @Test("An unresponsive link is torn down as an unexpected drop and reconnected")
    func unresponsiveLinkIsTornDownAndReconnected() async {
        let (transport, connection) = await Self.connect(ackTimeoutNanoseconds: 10_000_000)
        defer { connection.disconnect() }

        let reconnected = await Self.waitUntil { transport.connectCalls.count == 2 }

        #expect(reconnected)
        #expect(connection.logs.contains { $0.summary.contains("unresponsive") })
    }
}
