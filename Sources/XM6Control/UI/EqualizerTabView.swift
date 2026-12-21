import SwiftUI
import XM6AppCore
import XM6Protocol

struct EqualizerTabView: View {
    @ObservedObject var viewModel: HeadsetViewModel

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    private var activePreset: EQPreset? {
        viewModel.headsetState.equalizer?.preset
    }

    private var bands: [Int]? {
        viewModel.headsetState.equalizer?.bands
    }

    private var presetOptions: [EQPreset] {
        var presets = EQPreset.knownCases
        if let activePreset, !presets.contains(activePreset) {
            presets.append(activePreset)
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
                                get: { activePreset },
                                set: { if let preset = $0 { viewModel.setEqualizerPreset(preset) } }
                            )
                        ) {
                            if activePreset == nil {
                                Text("Syncing…").tag(EQPreset?.none)
                            }
                            ForEach(presetOptions) { preset in
                                Text(preset.displayName).tag(Optional(preset))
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
                        .accessibilityLabel("Reset all bands to 0 dB")
                        .disabled(bands == nil)
                    }

                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(0..<EqualizerState.bandCount, id: \.self) { index in
                            bandColumn(index: index, gain: bands?[index])
                        }
                    }
                    .disabled(bands == nil)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .overlay {
                        if bands == nil {
                            Text("Waiting for band levels…")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(.regularMaterial))
                        }
                    }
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

    private func bandColumn(index: Int, gain: Int?) -> some View {
        let label = EqualizerState.bandLabels[index]
        return VStack(spacing: 4) {
            Text(gain.map { $0 > 0 ? "+\($0)" : "\($0)" } ?? "–")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle((gain ?? 0) == 0 ? Color.secondary : Color.accentColor)
                .frame(height: 11)
                .accessibilityHidden(true)

            VerticalGainSlider(
                label: label.hasSuffix("k") ? "\(label.dropLast()) kilohertz" : "\(label) hertz",
                value: gain,
                range: EqualizerState.minGain...EqualizerState.maxGain
            ) { newGain in
                viewModel.setEqualizerBand(index: index, gain: newGain)
            }
            .frame(width: 24, height: 96)

            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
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
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
