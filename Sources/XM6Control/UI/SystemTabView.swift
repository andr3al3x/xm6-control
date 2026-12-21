import SwiftUI
import XM6AppCore
import XM6Protocol

struct SystemTabView: View {
    @ObservedObject var viewModel: HeadsetViewModel

    private var activeAutoPowerOff: AutoPowerOffMode? {
        viewModel.headsetState.smartFeatures.autoPowerOff
    }

    private var autoPowerOffOptions: [AutoPowerOffMode] {
        var modes = AutoPowerOffMode.knownCases
        if let activeAutoPowerOff, !modes.contains(activeAutoPowerOff) {
            modes.append(activeAutoPowerOff)
        }
        return modes
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ControlCard {
                VStack(alignment: .leading, spacing: 11) {
                    ControlToggleRow(
                        icon: "bubble.left.and.exclamationmark.bubble.right",
                        title: "Speak-to-Chat",
                        subtitle: "Pause playback when you start speaking",
                        value: viewModel.headsetState.smartFeatures.speakToChatEnabled,
                        onChange: { viewModel.setSpeakToChat($0) }
                    )

                    Divider().opacity(0.55)

                    ControlToggleRow(
                        icon: "laptopcomputer.and.iphone",
                        title: "Multipoint Connection",
                        subtitle: viewModel.multipointSubtitle,
                        value: viewModel.headsetState.smartFeatures.multipointEnabled,
                        onChange: { viewModel.setMultipoint($0) }
                    )

                    Divider().opacity(0.55)

                    ControlToggleRow(
                        icon: "ear",
                        title: "Wearing Detection",
                        subtitle: "Pause when headphones are taken off",
                        value: viewModel.headsetState.smartFeatures.pauseWhenTakenOff,
                        onChange: { viewModel.setPauseWhenRemoved($0) }
                    )

                    Divider().opacity(0.55)

                    ControlToggleRow(
                        icon: "arrow.up.right.square",
                        title: "Launch at Login",
                        subtitle: "Start XM6Control automatically on startup",
                        value: viewModel.launchAtLogin,
                        onChange: { viewModel.setLaunchAtLogin($0) }
                    )

                    if viewModel.launchAtLoginRequiresApproval {
                        HStack(spacing: 8) {
                            Text("Waiting for your approval in Login Items.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Open Login Items…") {
                                viewModel.openLoginItemsSettings()
                            }
                            .controlSize(.small)
                        }
                    }

                    if let error = viewModel.launchAtLoginError {
                        Text(error)
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                    }
                }
            }

            ControlCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Auto Power Off", systemImage: "timer")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Picker(
                            "Auto Power Off",
                            selection: Binding(
                                get: { activeAutoPowerOff },
                                set: { if let mode = $0 { viewModel.setAutoPowerOff(mode) } }
                            )
                        ) {
                            if activeAutoPowerOff == nil {
                                Text("Not reported").tag(AutoPowerOffMode?.none)
                            }
                            ForEach(autoPowerOffOptions) { mode in
                                Text(mode.displayName).tag(Optional(mode))
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 146)
                        .disabled(activeAutoPowerOff == nil)
                    }
                }
            }
        }
        .onAppear { viewModel.refreshLaunchAtLoginStatus() }
    }
}
