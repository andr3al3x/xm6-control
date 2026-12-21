import AppKit
import SwiftUI
import XM6AppCore
import XM6Protocol

struct MenuBarContentView: View {
    @ObservedObject var viewModel: HeadsetViewModel

    private static let width: CGFloat = 356
    /// Keeps the popover from changing height between tabs; taller content still grows it.
    private static let connectedMinHeight: CGFloat = 481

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
        .frame(width: Self.width)
        .frame(minHeight: viewModel.connectionState.isConnected ? Self.connectedMinHeight : nil, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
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
                Text(viewModel.displayDeviceName ?? "Sony WH-1000XM6")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6.5, height: 6.5)
                    Text(viewModel.status.title)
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
                .accessibilityLabel("Refresh headset status")
            }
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
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.red.opacity(0.1))
                        )
                    }

                    HStack(spacing: 8) {
                        Button {
                            viewModel.connectSelectedDevice()
                        } label: {
                            HStack(spacing: 6) {
                                if viewModel.connectionState.isBusy {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(viewModel.connectionState.isBusy ? viewModel.status.title : "Connect")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!viewModel.canConnect)

                        if viewModel.connectionState.isBusy {
                            Button("Cancel") {
                                viewModel.disconnect()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .controlSize(.regular)
                }
            }

            Text("Pair your WH-1000XM6 in macOS Bluetooth Settings first, then select it above and click Connect.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
    }
}
