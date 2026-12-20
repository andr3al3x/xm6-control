import SwiftUI
import XM6AppCore
import XM6Protocol

struct SoundTabView: View {
    @ObservedObject var viewModel: HeadsetViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ControlCard {
                VStack(alignment: .leading, spacing: 10) {
                    SectionCaption(title: "Noise Control")

                    HStack(spacing: 8) {
                        NoiseControlTile(
                            icon: "waveform.slash",
                            title: "ANC",
                            isSelected: viewModel.headsetState.noiseControl?.kind == .noiseCanceling
                        ) {
                            viewModel.setNoiseControlKind(.noiseCanceling)
                        }

                        NoiseControlTile(
                            icon: "ear.and.waveform",
                            title: "Ambient",
                            isSelected: viewModel.headsetState.noiseControl?.kind == .ambientSound
                        ) {
                            viewModel.setNoiseControlKind(.ambientSound)
                        }

                        NoiseControlTile(
                            icon: "speaker.slash",
                            title: "Off",
                            isSelected: viewModel.headsetState.noiseControl?.kind == .off
                        ) {
                            viewModel.setNoiseControlKind(.off)
                        }
                    }

                    if case .ambientSound(let level, let focusOnVoice, let autoAmbient) = viewModel.headsetState.noiseControl {
                        Divider()
                            .opacity(0.6)

                        VStack(alignment: .leading, spacing: 10) {
                            AmbientLevelControl(level: level) { newLevel, immediate in
                                viewModel.setAmbientLevel(newLevel, immediate: immediate)
                            }

                            ControlToggleRow(
                                icon: "person.wave.2",
                                title: "Focus on Voice",
                                subtitle: "Pass through speech while reducing noise",
                                isOn: Binding(
                                    get: { focusOnVoice },
                                    set: { viewModel.setFocusOnVoice($0) }
                                )
                            )

                            ControlToggleRow(
                                icon: "sparkles",
                                title: "Auto Ambient Sound",
                                subtitle: "Adapt level automatically to surroundings",
                                isOn: Binding(
                                    get: { autoAmbient },
                                    set: { viewModel.setAutoAmbient($0) }
                                )
                            )
                        }
                    }
                }
            }

            ControlCard {
                ControlToggleRow(
                    icon: "hifispeaker.fill",
                    title: "DSEE Extreme",
                    subtitle: "AI upscaling for compressed audio",
                    isOn: Binding(
                        get: { viewModel.headsetState.smartFeatures.dseeExtremeEnabled ?? false },
                        set: { viewModel.setDSEE($0) }
                    )
                )
                .disabled(viewModel.headsetState.smartFeatures.dseeExtremeEnabled == nil)
            }
        }
    }
}

private final class AmbientDragState: ObservableObject {
    @Published var isEditing = false
    @Published var draftLevel: Double = 15
}

/// Native macOS slider for Ambient Sound level (1–20) with isolated draft state
/// so incoming headset notifications never fight the user while dragging.
private struct AmbientLevelControl: View {
    let level: Int
    let onCommit: (Int, Bool) -> Void

    @StateObject private var drag = AmbientDragState()

    private var displayedLevel: Int {
        drag.isEditing ? Int(drag.draftLevel.rounded()) : level
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Ambient Level", systemImage: "dial.medium")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text("\(displayedLevel) / 20")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }

            HStack(spacing: 8) {
                Button {
                    let next = NoiseControlMode.clampedAmbientLevel(displayedLevel - 1)
                    if next != displayedLevel {
                        onCommit(next, true)
                    }
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(displayedLevel <= NoiseControlMode.minAmbientLevel)

                Slider(
                    value: Binding(
                        get: { drag.isEditing ? drag.draftLevel : Double(level) },
                        set: { newValue in
                            drag.isEditing = true
                            drag.draftLevel = newValue
                            let stepped = NoiseControlMode.clampedAmbientLevel(Int(newValue.rounded()))
                            onCommit(stepped, false)
                        }
                    ),
                    in: Double(NoiseControlMode.minAmbientLevel)...Double(NoiseControlMode.maxAmbientLevel),
                    step: 1,
                    onEditingChanged: { editing in
                        if editing {
                            drag.draftLevel = Double(level)
                            drag.isEditing = true
                        } else {
                            let finalLevel = NoiseControlMode.clampedAmbientLevel(Int(drag.draftLevel.rounded()))
                            drag.isEditing = false
                            onCommit(finalLevel, true)
                        }
                    }
                )
                .controlSize(.small)

                Button {
                    let next = NoiseControlMode.clampedAmbientLevel(displayedLevel + 1)
                    if next != displayedLevel {
                        onCommit(next, true)
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(displayedLevel >= NoiseControlMode.maxAmbientLevel)
            }
        }
    }
}
