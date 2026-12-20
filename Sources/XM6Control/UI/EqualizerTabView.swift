import SwiftUI
import XM6AppCore
import XM6Protocol

struct EqualizerTabView: View {
    @ObservedObject var viewModel: HeadsetViewModel

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    private var activeEqualizer: EqualizerState {
        viewModel.headsetState.equalizer ?? EqualizerState()
    }

    private var presetOptions: [EQPreset] {
        var presets = EQPreset.knownCases
        if !presets.contains(activeEqualizer.preset) {
            presets.append(activeEqualizer.preset)
        }
        return presets
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ControlCard(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        SectionCaption(title: "10-Band Equalizer")
                        Spacer()

                        Picker(
                            "EQ Preset",
                            selection: Binding(
                                get: { activeEqualizer.preset },
                                set: { viewModel.setEqualizerPreset($0) }
                            )
                        ) {
                            ForEach(presetOptions) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 118)

                        Button {
                            viewModel.resetEqualizerBands()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Reset all bands to 0 dB")
                    }

                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(0..<EqualizerState.bandCount, id: \.self) { index in
                            let gain = activeEqualizer.bands[index]
                            VStack(spacing: 4) {
                                Text(gain > 0 ? "+\(gain)" : "\(gain)")
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundStyle(gain == 0 ? Color.secondary : Color.accentColor)
                                    .frame(height: 11)

                                VerticalGainSlider(
                                    value: gain,
                                    range: EqualizerState.minGain...EqualizerState.maxGain
                                ) { newGain in
                                    viewModel.setEqualizerBand(index: index, gain: newGain)
                                }
                                .frame(width: 24, height: 96)

                                Text(EqualizerState.bandLabels[index])
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                }
            }

            ControlCard(padding: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SectionCaption(title: "Curated XM6 Profiles")
                        Spacer()
                        Text("Community & review curves")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }

                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(CuratedEQProfile.xm6Profiles) { profile in
                            CuratedProfileTile(
                                profile: profile,
                                isActive: viewModel.headsetState.equalizer?.preset.isCustom == true
                                    && viewModel.headsetState.equalizer?.bands == profile.bands
                            ) {
                                viewModel.applyCuratedEQProfile(profile)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct CuratedProfileTile: View {
    let profile: CuratedEQProfile
    let isActive: Bool
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: profile.iconName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isActive ? Color.white : Color.accentColor)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(profile.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isActive ? Color.white : Color.primary)
                        .lineLimit(1)
                    Text("via \(profile.source)")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(isActive ? Color.white.opacity(0.85) : Color.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isActive
                            ? Color.accentColor
                            : Color.primary.opacity(hover.isHovered ? 0.10 : 0.05)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isActive ? Color.white.opacity(0.18) : Color.primary.opacity(0.07),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .help("\(profile.name) (\(profile.source)) — \(profile.subtitle)")
    }
}
