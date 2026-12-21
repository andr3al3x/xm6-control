import SwiftUI
import XM6AppCore
import XM6Protocol

struct DeviceTabView: View {
    @ObservedObject var viewModel: HeadsetViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ControlCard {
                VStack(alignment: .leading, spacing: 8) {
                    DevicePickerSection(viewModel: viewModel)

                    HStack(spacing: 8) {
                        if viewModel.canSwitchDevice, let device = viewModel.selectedDevice {
                            Button {
                                viewModel.connectSelectedDevice()
                            } label: {
                                Text("Switch to \(device.name)")
                                    .lineLimit(1)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Spacer(minLength: 0)
                        Button("Disconnect") {
                            viewModel.disconnect()
                        }
                        .buttonStyle(.bordered)
                    }
                    .controlSize(.small)
                }
            }

            ControlCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        SectionCaption(title: "Protocol Log (\(viewModel.logs.count))")
                        Spacer()

                        Button {
                            viewModel.copyLogsToPasteboard()
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                        .disabled(viewModel.logs.isEmpty)

                        Button("Clear") {
                            viewModel.clearLogs()
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                        .disabled(viewModel.logs.isEmpty)
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            if viewModel.logs.isEmpty {
                                Text("No protocol frames captured yet.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .padding(6)
                            } else {
                                ForEach(viewModel.logs.suffix(40).reversed()) { entry in
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 5) {
                                            Text(entry.direction.rawValue)
                                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                                .foregroundStyle(logColor(for: entry.direction))
                                                .frame(width: 26, alignment: .leading)
                                            Text(entry.summary)
                                                .font(.system(size: 10.5))
                                                .lineLimit(1)
                                        }
                                        if !entry.hex.isEmpty {
                                            Text(entry.hex)
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                                .padding(.leading, 31)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // The popover is sized from its content, so the scrolling log needs a height of its own.
                    .frame(height: 209)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                }
            }
        }
    }

    private func logColor(for direction: LogDirection) -> Color {
        switch direction {
        case .tx: return .blue
        case .rx: return .green
        case .info: return .orange
        }
    }
}

/// Reusable paired Bluetooth device selector used in both the Device tab and Disconnected state.
struct DevicePickerSection: View {
    @ObservedObject var viewModel: HeadsetViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionCaption(title: "Paired Bluetooth Device")
                Spacer()
                Button {
                    viewModel.refreshPairedDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("Refresh paired Bluetooth devices")
                .accessibilityLabel("Refresh paired Bluetooth devices")
            }

            if viewModel.pairedDevices.isEmpty {
                Text("No paired devices found. Check Bluetooth permission in System Settings → Privacy & Security → Bluetooth.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Picker("Device", selection: $viewModel.selectedDeviceID) {
                    if viewModel.selectedDeviceID == nil {
                        Text("Select a device").tag(String?.none)
                    }
                    ForEach(viewModel.pairedDevices) { device in
                        HStack {
                            Text(device.name)
                            if device.isConnected {
                                Text("• Connected")
                            }
                        }
                        .tag(Optional(device.id))
                    }
                }
                .labelsHidden()
                .controlSize(.regular)
            }
        }
    }
}
