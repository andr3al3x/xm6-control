import Foundation
import Testing
import XM6AppCore
import XM6Protocol

@MainActor
private final class FakeBluetoothTransport: BluetoothTransport {
    var onDataReceived: ((Data) -> Void)?
    var onDisconnected: ((String?) -> Void)?

    var devices: [BluetoothDeviceInfo]
    var connectError: Error?
    var sendError: Error?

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
        if let connectError {
            throw connectError
        }
    }

    func disconnect() {
        disconnectCount += 1
    }

    func send(_ data: Data) throws {
        if let sendError {
            throw sendError
        }
        sentFrames.append(data)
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

@MainActor
private final class FakeLaunchAtLoginManager: LaunchAtLoginManaging {
    var isEnabled = false

    func setEnabled(_ enabled: Bool) throws {
        isEnabled = enabled
    }
}

@Suite("HeadsetConnection & XM6AppCore")
@MainActor
struct HeadsetConnectionTests {
    private static let sampleXM6 = BluetoothDeviceInfo(
        id: "aa-bb-cc-dd-ee-ff",
        name: "WH-1000XM6",
        address: "AA:BB:CC:DD:EE:FF",
        isConnected: true
    )

    private static let protocolInfoPayload = Data([
        MDRCommandID.connectRetProtocolInfo.rawValue,
        0x00,
        0x00, 0x00, 0x02, 0x00,
    ])

    private static let noiseCancelingPayload = Data([
        MDRCommandID.ncAsmRetParam.rawValue,
        NCASMFormat.xm6.rawValue,
        0x01,
        0x01,
        0x00,
    ])

    private static let aacCodecPayload = Data([
        MDRCommandID.commonRetStatus.rawValue,
        MDRInquiredType.commonAudioCodec,
        0x02,
    ])

    private static func makeBatteryPayload(level: UInt8, isCharging: Bool) -> Data {
        Data([
            MDRCommandID.powerNtfyParam.rawValue,
            MDRInquiredType.powerBattery,
            level,
            isCharging ? 0x01 : 0x00,
        ])
    }

    private static func makeTestConfig(
        autoConnectOnLaunch: Bool = false,
        reconnectDelaysNanoseconds: [UInt64] = [20_000_000]
    ) -> HeadsetConnectionConfig {
        HeadsetConnectionConfig(
            ackTimeoutNanoseconds: 500_000_000,
            handshakeTimeoutNanoseconds: 500_000_000,
            batteryPollIntervalNanoseconds: 60_000_000_000,
            reconnectDelaysNanoseconds: reconnectDelaysNanoseconds,
            autoConnectOnLaunch: autoConnectOnLaunch,
            observeSystemWake: false
        )
    }

    private static func waitUntil(
        timeoutNanoseconds: UInt64 = 1_000_000_000,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let step: UInt64 = 5_000_000
        var elapsed: UInt64 = 0
        while elapsed < timeoutNanoseconds {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: step)
            elapsed += step
        }
        return condition()
    }

    private static func drainInitialSync(transport: FakeBluetoothTransport) throws {
        for _ in 0..<MDRSession.initialSyncCommands.count {
            guard let lastWire = transport.sentFrames.last else { break }
            let frame = try MDRFrame.decode(lastWire)
            if frame.dataType == .dataMdr || frame.dataType == .dataMdrNo2 {
                transport.simulateAck(forReceivedSequence: frame.sequenceNumber)
            }
        }
    }

    @Test("Curated XM6 EQ profiles are valid 10-band profiles with sources")
    func curatedEQProfilesAreValid() {
        let profiles = CuratedEQProfile.xm6Profiles
        #expect(!profiles.isEmpty)

        for profile in profiles {
            #expect(profile.bands.count == EqualizerState.bandCount)
            #expect(!profile.source.isEmpty)
            for gain in profile.bands {
                #expect((EqualizerState.minGain...EqualizerState.maxGain).contains(gain))
            }
        }
    }

    @Test("Handshake stays in handshaking until headset replies with a valid protocol frame")
    func handshakeLifecycleRequiresProtocolReply() async {
        let transport = FakeBluetoothTransport(devices: [Self.sampleXM6])
        let connection = HeadsetConnection(transport: transport, config: Self.makeTestConfig())
        defer { connection.disconnect() }

        connection.connect(to: Self.sampleXM6)

        let reachedHandshaking = await Self.waitUntil {
            transport.connectCalls.count == 1
                && connection.connectionState == .handshaking(deviceName: Self.sampleXM6.name)
        }
        #expect(reachedHandshaking)
        #expect(connection.connectionState == .handshaking(deviceName: Self.sampleXM6.name))
        #expect(!connection.connectionState.isConnected)
        #expect(!transport.sentFrames.isEmpty)

        transport.simulateIncomingPayload(Self.protocolInfoPayload)

        #expect(connection.connectionState == .connected(deviceName: Self.sampleXM6.name))
    }

    @Test("Unrelated battery notification updates battery without clobbering pending Ambient mode")
    func singleStateOwnershipPreservesPendingNoiseControl() async {
        let transport = FakeBluetoothTransport(devices: [Self.sampleXM6])
        let connection = HeadsetConnection(transport: transport, config: Self.makeTestConfig())
        let viewModel = HeadsetViewModel(connection: connection, launchAtLoginManager: FakeLaunchAtLoginManager())
        defer { connection.disconnect() }

        connection.connect(to: Self.sampleXM6)
        let reachedHandshaking = await Self.waitUntil {
            connection.connectionState == .handshaking(deviceName: Self.sampleXM6.name)
        }
        #expect(reachedHandshaking)

        transport.simulateIncomingPayload(Self.protocolInfoPayload)
        transport.simulateIncomingPayload(Self.noiseCancelingPayload)
        #expect(viewModel.connectionState.isConnected)
        #expect(viewModel.headsetState.noiseControl == .noiseCanceling)

        let desiredAmbient = NoiseControlMode.ambientSound(level: 14, focusOnVoice: true, autoAmbient: false)
        viewModel.setNoiseControl(desiredAmbient)
        #expect(viewModel.headsetState.noiseControl == desiredAmbient)

        transport.simulateIncomingPayload(Self.makeBatteryPayload(level: 82, isCharging: true))

        #expect(viewModel.headsetState.battery == BatteryStatus(level: 82, isCharging: true))
        #expect(viewModel.headsetState.noiseControl == desiredAmbient)
    }

    @Test("Send failure rolls back optimistic state to last confirmed state")
    func rollbackOnSendFailure() async throws {
        let transport = FakeBluetoothTransport(devices: [Self.sampleXM6])
        let connection = HeadsetConnection(transport: transport, config: Self.makeTestConfig())
        defer { connection.disconnect() }

        connection.connect(to: Self.sampleXM6)
        let reachedHandshaking = await Self.waitUntil {
            connection.connectionState == .handshaking(deviceName: Self.sampleXM6.name)
        }
        #expect(reachedHandshaking)

        try Self.drainInitialSync(transport: transport)
        transport.simulateIncomingPayload(Self.protocolInfoPayload)
        transport.simulateIncomingPayload(Self.noiseCancelingPayload)
        #expect(connection.connectionState.isConnected)
        #expect(connection.headsetState.noiseControl == .noiseCanceling)

        transport.sendError = TransportError.writeFailed(-1)
        connection.sendCommands([.setNoiseControl(.off, format: .xm6)])

        #expect(connection.headsetState.noiseControl == .noiseCanceling)
    }

    @Test("Explicit disconnect resets connection state and clears headset state")
    func unifiedDisconnectCleanup() async {
        let transport = FakeBluetoothTransport(devices: [Self.sampleXM6])
        let connection = HeadsetConnection(transport: transport, config: Self.makeTestConfig())

        connection.connect(to: Self.sampleXM6)
        let reachedHandshaking = await Self.waitUntil {
            connection.connectionState == .handshaking(deviceName: Self.sampleXM6.name)
        }
        #expect(reachedHandshaking)

        transport.simulateIncomingPayload(Self.protocolInfoPayload)
        transport.simulateIncomingPayload(Self.makeBatteryPayload(level: 75, isCharging: false))
        transport.simulateIncomingPayload(Self.aacCodecPayload)
        transport.simulateIncomingPayload(Self.noiseCancelingPayload)

        #expect(connection.connectionState.isConnected)
        #expect(connection.headsetState.battery == BatteryStatus(level: 75, isCharging: false))
        #expect(connection.headsetState.audioCodec == .aac)
        #expect(connection.headsetState.noiseControl == .noiseCanceling)

        connection.disconnect()

        #expect(connection.connectionState == .disconnected)
        #expect(connection.headsetState.battery == nil)
        #expect(connection.headsetState.audioCodec == nil)
        #expect(connection.headsetState.noiseControl == nil)
        #expect(transport.disconnectCount > 0)
    }

    @Test("Auto-connect on launch initiates connection to connected paired WH-1000XM6")
    func autoConnectOnLaunchInitiatesConnection() async {
        let transport = FakeBluetoothTransport(devices: [Self.sampleXM6])
        let connection = HeadsetConnection(
            transport: transport,
            config: Self.makeTestConfig(autoConnectOnLaunch: true)
        )
        defer { connection.disconnect() }

        let started = await Self.waitUntil {
            transport.connectCalls.count == 1
                && connection.connectionState == .handshaking(deviceName: Self.sampleXM6.name)
        }
        #expect(started)
        #expect(transport.connectCalls == [Self.sampleXM6])
    }

    @Test("Unexpected disconnect triggers auto-reconnect backoff")
    func unexpectedDisconnectTriggersAutoReconnect() async {
        let transport = FakeBluetoothTransport(devices: [Self.sampleXM6])
        let connection = HeadsetConnection(
            transport: transport,
            config: Self.makeTestConfig(reconnectDelaysNanoseconds: [20_000_000])
        )
        defer { connection.disconnect() }

        connection.connect(to: Self.sampleXM6)
        let reachedHandshaking = await Self.waitUntil {
            transport.connectCalls.count == 1
                && connection.connectionState == .handshaking(deviceName: Self.sampleXM6.name)
        }
        #expect(reachedHandshaking)

        transport.simulateIncomingPayload(Self.protocolInfoPayload)
        #expect(connection.connectionState.isConnected)

        transport.simulateDisconnect(reason: "RFCOMM link dropped")
        #expect(connection.connectionState == .disconnected)

        let retried = await Self.waitUntil {
            transport.connectCalls.count == 2
                && connection.connectionState == .handshaking(deviceName: Self.sampleXM6.name)
        }
        #expect(retried)
    }

    @Test("Explicit disconnect suppresses auto-reconnect")
    func explicitDisconnectSuppressesAutoReconnect() async {
        let transport = FakeBluetoothTransport(devices: [Self.sampleXM6])
        let connection = HeadsetConnection(
            transport: transport,
            config: Self.makeTestConfig(reconnectDelaysNanoseconds: [20_000_000])
        )

        connection.connect(to: Self.sampleXM6)
        let reachedHandshaking = await Self.waitUntil {
            transport.connectCalls.count == 1
                && connection.connectionState == .handshaking(deviceName: Self.sampleXM6.name)
        }
        #expect(reachedHandshaking)

        transport.simulateIncomingPayload(Self.protocolInfoPayload)
        #expect(connection.connectionState.isConnected)

        connection.disconnect()
        transport.simulateDisconnect(reason: "Channel closed after user disconnect")

        try? await Task.sleep(nanoseconds: 60_000_000)

        #expect(transport.connectCalls.count == 1)
        #expect(connection.connectionState == .disconnected)
    }

    @Test("Transport connect error transitions connection state to failed")
    func connectFailureTransitionsToFailed() async {
        let transport = FakeBluetoothTransport(devices: [Self.sampleXM6])
        transport.connectError = TransportError.rfcommOpenFailed(-1)
        let connection = HeadsetConnection(
            transport: transport,
            config: Self.makeTestConfig(reconnectDelaysNanoseconds: [])
        )

        connection.connect(to: Self.sampleXM6)

        let reachedFailed = await Self.waitUntil {
            if case .failed = connection.connectionState {
                return true
            }
            return false
        }
        #expect(reachedFailed)
        #expect(transport.connectCalls == [Self.sampleXM6])
    }
}
