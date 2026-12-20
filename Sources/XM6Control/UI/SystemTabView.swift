import SwiftUI
import XM6Protocol

struct SystemTabView: View {
    @ObservedObject var viewModel: HeadsetViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ControlCard {
                VStack(alignment: .leading, spacing: 11) {
                    ControlToggleRow(
                        icon: "bubble.left.and.exclamationmark.bubble.right",
                        title: "Speak-to-Chat",
                        subtitle: "Pause playback when you start speaking",
                        isOn: Binding(
                            get: { viewModel.headsetState.smartFeatures.speakToChatEnabled },
                            set: { viewModel.setSpeakToChat($0) }
                        )
                    )

                    Divider().opacity(0.55)

                    ControlToggleRow(
                        icon: "laptopcomputer.and.iphone",
                        title: "Multipoint Connection",
                        subtitle: "Stay connected to 2 devices at once",
                        isOn: Binding(
                            get: { viewModel.headsetState.smartFeatures.multipointEnabled },
                            set: { viewModel.setMultipoint($0) }
                        )
                    )

                    Divider().opacity(0.55)

                    ControlToggleRow(
                        icon: "ear",
                        title: "Wearing Detection",
                        subtitle: "Pause when headphones are taken off",
                        isOn: Binding(
                            get: { viewModel.headsetState.smartFeatures.pauseWhenTakenOff },
                            set: { viewModel.setPauseWhenRemoved($0) }
                        )
                    )

                    Divider().opacity(0.55)

                    ControlToggleRow(
                        icon: "arrow.up.right.square",
                        title: "Launch at Login",
                        subtitle: "Start XM6Control automatically on startup",
                        isOn: Binding(
                            get: { viewModel.launchAtLogin },
                            set: { viewModel.setLaunchAtLogin($0) }
                        )
                    )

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
                                get: { viewModel.headsetState.smartFeatures.autoPowerOff },
                                set: { viewModel.setAutoPowerOff($0) }
                            )
                        ) {
                            ForEach(AutoPowerOffMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 146)
                    }

                    Divider().opacity(0.55)

                    HStack {
                        Label("Headset Power", systemImage: "power")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()

                        if viewModel.showPowerOffConfirm {
                            HStack(spacing: 6) {
                                Button("Cancel") {
                                    viewModel.showPowerOffConfirm = false
                                }
                                .controlSize(.small)

                                Button("Turn Off") {
                                    viewModel.showPowerOffConfirm = false
                                    viewModel.powerOffHeadset()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                                .controlSize(.small)
                            }
                        } else {
                            Button("Power Off…") {
                                viewModel.showPowerOffConfirm = true
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }
}
