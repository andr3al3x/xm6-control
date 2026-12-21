import Foundation
import Testing
import XM6AppCore
import XM6Protocol

@Suite("Status, menu and battery presentation")
@MainActor
struct HeadsetPresentationTests {
    private static let device = BluetoothDeviceInfo(
        id: "aa-bb-cc-dd-ee-ff", name: "WH-1000XM6", address: "AA:BB:CC:DD:EE:FF", isConnected: true)
    private static let other = BluetoothDeviceInfo(
        id: "11-22-33-44-55-66", name: "WH-1000XM4", address: "11:22:33:44:55:66", isConnected: false)

    private static func makeViewModel(
        _ transport: FakeBluetoothTransport,
        launchAtLoginManager: FakeLaunchAtLoginManager = FakeLaunchAtLoginManager()
    ) -> HeadsetViewModel {
        let connection = HeadsetConnection(
            transport: transport,
            config: HeadsetConnectionConfig(autoConnectOnLaunch: false, observeSystemWake: false)
        )
        return HeadsetViewModel(connection: connection, launchAtLoginManager: launchAtLoginManager)
    }

    /// Connects and completes the handshake, leaving every setting unreported.
    private static func connectedViewModel(_ transport: FakeBluetoothTransport) async -> HeadsetViewModel {
        let viewModel = makeViewModel(transport)
        viewModel.connectSelectedDevice()
        for _ in 0..<200 where viewModel.connectionState != .handshaking(deviceName: device.name) {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        transport.simulateIncomingPayload(Data([0x01, 0x00, 0x00, 0x00, 0x02, 0x00]))
        return viewModel
    }

    @Test(
        "Battery band changes at 40 and 20 percent",
        arguments: [
            (41, BatteryLevelBand.normal), (40, .low), (21, .low), (20, .critical),
        ])
    func batteryBand(level: Int, band: BatteryLevelBand) {
        #expect(BatteryLevelBand(level: level) == band)
    }

    @Test(
        "Every state that is not connected is named",
        arguments: [
            (ConnectionState.disconnected, true, "Disconnected"),
            (.connecting(deviceName: "X"), true, "Connecting…"),
            (.handshaking(deviceName: "X"), true, "Syncing…"),
            (.failed(reason: "r"), true, "Connection failed"),
            (.disconnected, false, "Bluetooth unavailable"),
            (.failed(reason: "r"), false, "Bluetooth unavailable"),
        ])
    func statusTitle(state: ConnectionState, isBluetoothAvailable: Bool, title: String) {
        #expect(HeadsetStatus(connectionState: state, isBluetoothAvailable: isBluetoothAvailable).title == title)
    }

    @Test("An unreported toggle cannot be flipped")
    func unreportedToggleHasNoFlippedValue() {
        #expect(ReportedToggle(nil) == .unknown)
        #expect(ReportedToggle(nil).toggledValue == nil)
        #expect(ReportedToggle(false).toggledValue == true)
    }

    @Test("Connect is unavailable while an attempt is running, and the title names the device")
    func connectUnavailableWhileBusy() {
        let transport = FakeBluetoothTransport(devices: [Self.device])
        let viewModel = Self.makeViewModel(transport)
        defer { viewModel.disconnect() }
        #expect(viewModel.canConnect)

        viewModel.connectSelectedDevice()

        #expect(!viewModel.canConnect)
        #expect(viewModel.menuStatusTitle == "WH-1000XM6 · Connecting…")
    }

    @Test("Choosing another device while connected offers a switch and keeps the connected name")
    func otherDeviceOffersSwitch() async {
        let transport = FakeBluetoothTransport(devices: [Self.device, Self.other])
        let viewModel = await Self.connectedViewModel(transport)
        defer { viewModel.disconnect() }
        #expect(!viewModel.canSwitchDevice)

        viewModel.selectedDeviceID = Self.other.id

        #expect(viewModel.canSwitchDevice)
        #expect(viewModel.displayDeviceName == Self.device.name)
    }

    @Test("The selected device survives a refresh that changes its link state")
    func selectionSurvivesRefresh() {
        let transport = FakeBluetoothTransport(devices: [Self.device, Self.other])
        let viewModel = Self.makeViewModel(transport)
        viewModel.selectedDeviceID = Self.other.id
        transport.devices = [
            Self.device,
            BluetoothDeviceInfo(id: Self.other.id, name: Self.other.name, address: Self.other.address, isConnected: true),
        ]

        viewModel.refreshPairedDevices()

        #expect(viewModel.selectedDeviceID == Self.other.id)
    }

    @Test("Unreported noise mode and charging state are labelled unknown")
    func unknownValuesInAccessibilityLabel() async {
        let transport = FakeBluetoothTransport(devices: [Self.device])
        let viewModel = await Self.connectedViewModel(transport)
        defer { viewModel.disconnect() }
        transport.simulateIncomingPayload(Data([0x23, 0x00, 55, 0x07]))

        #expect(viewModel.menuBarAccessibilityLabel == "WH-1000XM6 — Noise Control Unknown, 55%, charging state unknown")
    }

    @Test("An unreported device list reads differently from an empty one")
    func unreportedDeviceListDiffersFromEmpty() async {
        let transport = FakeBluetoothTransport(devices: [Self.device])
        let viewModel = await Self.connectedViewModel(transport)
        defer { viewModel.disconnect() }
        #expect(viewModel.multipointSubtitle == "Stay connected to 2 devices at once")

        transport.simulateIncomingPayload(Data([0x37, 0x00, 0x00]), dataType: .dataMdrNo2)

        #expect(viewModel.multipointSubtitle == "No connected devices")
    }

    @Test("Opening Login Items goes to the system boundary")
    func openLoginItems() {
        let manager = FakeLaunchAtLoginManager()
        let viewModel = Self.makeViewModel(FakeBluetoothTransport(), launchAtLoginManager: manager)

        viewModel.openLoginItemsSettings()

        #expect(manager.openedSettingsCount == 1)
    }
}
