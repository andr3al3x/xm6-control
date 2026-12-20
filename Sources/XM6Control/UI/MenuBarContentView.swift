import AppKit
import SwiftUI
import XM6Protocol

public enum ControlTab: String, CaseIterable, Identifiable {
    case sound = "Sound"
    case eq = "EQ"
    case system = "System"
    case device = "Device"

    public var id: String { rawValue }

    var iconName: String {
        switch self {
        case .sound: return "waveform"
        case .eq: return "slider.vertical.3"
        case .system: return "gearshape"
        case .device: return "antenna.radiowaves.left.and.right"
        }
    }
}

struct MenuBarContentView: View {
    @ObservedObject var viewModel: HeadsetViewModel

    var body: some View {
        VStack(spacing: 10) {
            headerSection

            if viewModel.connectionState.isConnected {
                PopoverTabBar(selection: $viewModel.selectedTab)

                Group {
                    switch viewModel.selectedTab {
                    case .sound:
                        SoundTabView(viewModel: viewModel)
                    case .eq:
                        EqualizerTabView(viewModel: viewModel)
                    case .system:
                        SystemTabView(viewModel: viewModel)
                    case .device:
                        DeviceTabView(viewModel: viewModel)
                    }
                }
            } else {
                disconnectedSection
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 356, height: viewModel.connectionState.isConnected ? 440 : 230, alignment: .top)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(
                        viewModel.connectionState.isConnected
                            ? Color.accentColor.opacity(0.18)
                            : Color.primary.opacity(0.08)
                    )
                    .frame(width: 36, height: 36)
                Image(systemName: viewModel.menuBarIconName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(viewModel.connectionState.isConnected ? Color.accentColor : Color.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.headsetState.deviceName ?? viewModel.selectedDevice?.name ?? "Sony WH-1000XM6")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6.5, height: 6.5)
                    Text(headerSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let fw = viewModel.headsetState.firmwareVersion, !fw.isEmpty {
                        Text("· v\(fw)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    if let codec = viewModel.headsetState.audioCodec?.displayName, viewModel.connectionState.isConnected {
                        Text(codec)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }
                }
            }

            Spacer(minLength: 6)

            if let battery = viewModel.headsetState.battery, viewModel.connectionState.isConnected {
                BatteryPill(battery: battery)
            }

            if viewModel.connectionState.isConnected {
                Button {
                    viewModel.refreshAllState()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("Refresh headset status")
            }
        }
    }

    private var headerSubtitle: String {
        switch viewModel.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .handshaking: return "Syncing…"
        case .disconnected: return "Disconnected"
        case .failed: return "Connection failed"
        }
    }

    private var statusDotColor: Color {
        switch viewModel.connectionState {
        case .connected: return .green
        case .connecting, .handshaking: return .orange
        case .failed: return .red
        case .disconnected: return .gray
        }
    }

    // MARK: - Disconnected State

    private var disconnectedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ControlCard {
                VStack(alignment: .leading, spacing: 10) {
                    DevicePickerSection(viewModel: viewModel)

                    if case .failed(let reason) = viewModel.connectionState {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                                .padding(.top, 1)
                            Text(reason)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.red.opacity(0.1))
                        )
                    }

                    Button {
                        viewModel.connectSelectedDevice()
                    } label: {
                        HStack(spacing: 6) {
                            if viewModel.connectionState.isBusy {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(viewModel.connectionState.isBusy ? "Connecting…" : "Connect")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(viewModel.selectedDevice == nil || viewModel.connectionState.isBusy)
                }
            }

            Text("Pair your WH-1000XM6 in macOS Bluetooth Settings first, then select it above and click Connect.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
    }
}
