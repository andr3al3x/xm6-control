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

                    if viewModel.headsetState.noiseControl == nil {
                        Text("Current mode not reported by the headset.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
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
                                value: focusOnVoice,
                                onChange: { viewModel.setFocusOnVoice($0) }
                            )

                            ControlToggleRow(
                                icon: "sparkles",
                                title: "Auto Ambient Sound",
                                subtitle: "Adapt level automatically to surroundings",
                                value: autoAmbient,
                                onChange: { viewModel.setAutoAmbient($0) }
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
                    value: viewModel.headsetState.smartFeatures.dseeExtremeEnabled,
                    onChange: { viewModel.setDSEE($0) }
                )
            }
        }
    }
}

private final class AmbientDragState: ObservableObject {
    /// Non-nil only between the pointer going down and up.
    @Published var draftLevel: Double?
}

/// Native macOS slider for Ambient Sound level (1–20) with isolated draft state
/// so incoming headset notifications never fight the user while dragging.
private struct AmbientLevelControl: View {
    let level: Int
    let onCommit: (Int, Bool) -> Void

    @StateObject private var drag = AmbientDragState()

    private var displayedLevel: Int {
        drag.draftLevel.map { Int($0.rounded()) } ?? level
    }

    private func step(by delta: Int) {
        let next = NoiseControlMode.clampedAmbientLevel(displayedLevel + delta)
        if next != displayedLevel {
            onCommit(next, true)
        }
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
                    step(by: -1)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Decrease ambient level")
                .disabled(displayedLevel <= NoiseControlMode.minAmbientLevel)

                Slider(
                    value: Binding(
                        get: { drag.draftLevel ?? Double(level) },
                        set: { newValue in
                            let stepped = NoiseControlMode.clampedAmbientLevel(Int(newValue.rounded()))
                            // A keyboard change has no editing-ended callback, so it must not open a draft.
                            let isDragging = drag.draftLevel != nil
                            if isDragging {
                                drag.draftLevel = newValue
                            }
                            onCommit(stepped, !isDragging)
                        }
                    ),
                    in: Double(NoiseControlMode.minAmbientLevel)...Double(NoiseControlMode.maxAmbientLevel),
                    step: 1,
                    onEditingChanged: { editing in
                        if editing {
                            drag.draftLevel = Double(level)
                        } else if let draft = drag.draftLevel {
                            drag.draftLevel = nil
                            let final = NoiseControlMode.clampedAmbientLevel(Int(draft.rounded()))
                            if final != level {
                                onCommit(final, true)
                            }
                        }
                    }
                )
                .controlSize(.small)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Ambient Level")
                .accessibilityValue("\(displayedLevel) of \(NoiseControlMode.maxAmbientLevel)")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: step(by: 1)
                    case .decrement: step(by: -1)
                    @unknown default: break
                    }
                }

                Button {
                    step(by: 1)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Increase ambient level")
                .disabled(displayedLevel >= NoiseControlMode.maxAmbientLevel)
            }
        }
    }
}
