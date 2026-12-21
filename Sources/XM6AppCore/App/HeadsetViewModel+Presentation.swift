import XM6Protocol

extension HeadsetViewModel {
    public var status: HeadsetStatus {
        HeadsetStatus(connectionState: connectionState, isBluetoothAvailable: connection.isBluetoothAvailable)
    }

    /// The headset being connected or connected to, else the selected one.
    public var displayDeviceName: String? {
        headsetState.deviceName ?? attemptDeviceName ?? selectedDevice?.name
    }

    private var attemptDeviceName: String? {
        switch connectionState {
        case .connecting(let name), .handshaking(let name), .connected(let name): return name
        case .disconnected, .failed: return nil
        }
    }

    public var selectedDeviceID: String? {
        get { selectedDevice?.id }
        set { selectedDevice = pairedDevices.first { $0.id == newValue } }
    }

    public var canConnect: Bool {
        !connectionState.isConnected && !connectionState.isBusy && selectedDevice != nil
    }

    public var canSwitchDevice: Bool {
        guard connectionState.isConnected, let selected = selectedDevice else { return false }
        return selected.id != connection.connectedDeviceID
    }

    public var menuStatusTitle: String {
        let name = (connectionState.isConnected ? displayDeviceName : attemptDeviceName) ?? "WH-1000XM6"
        guard connectionState.isConnected else {
            return "\(name) · \(status.title)"
        }
        var parts = [name]
        if let battery = headsetState.battery {
            parts.append("\(battery.level)%")
        }
        if let codec = headsetState.audioCodec?.displayName {
            parts.append(codec)
        }
        return parts.joined(separator: " · ")
    }

    public var menuBarIconName: String {
        guard connectionState.isConnected else {
            return "headphones"
        }
        switch headsetState.noiseControl {
        case .noiseCanceling:
            return "waveform.slash"
        case .ambientSound:
            return "ear.and.waveform"
        case .off, .none:
            return "headphones"
        }
    }

    public var menuBarAccessibilityLabel: String {
        guard connectionState.isConnected else {
            return "XM6Control — \(status.title)"
        }
        let mode: String
        switch headsetState.noiseControl {
        case .noiseCanceling: mode = "Noise Canceling"
        case .ambientSound: mode = "Ambient Sound"
        case .off: mode = "Noise Control Off"
        case .none: mode = "Noise Control Unknown"
        }
        var parts = [mode]
        if let battery = headsetState.battery {
            parts.append("\(battery.level)%")
            if let charging = battery.chargingDescription {
                parts.append(charging)
            }
        }
        return "WH-1000XM6 — \(parts.joined(separator: ", "))"
    }

    public var multipointSubtitle: String {
        guard let devices = headsetState.smartFeatures.connectedDevices else {
            return "Stay connected to 2 devices at once"
        }
        return devices.isEmpty ? "No connected devices" : devices.joined(separator: " · ")
    }
}
