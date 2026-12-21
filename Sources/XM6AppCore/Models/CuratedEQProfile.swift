import Foundation
import XM6Protocol

/// Curated 10-band EQ profiles tailored for the Sony WH-1000XM6 sound signature.
/// Applied with all 10 bands to the selected user slot, or to `Custom 1` while a built-in preset is selected.
public struct CuratedEQProfile: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let source: String
    public let subtitle: String
    public let iconName: String
    public let bands: [Int]

    public init(id: String, name: String, source: String, subtitle: String, iconName: String, bands: [Int]) {
        self.id = id
        self.name = name
        self.source = source
        self.subtitle = subtitle
        self.iconName = iconName
        self.bands = EqualizerState.normalizedBands(bands)
    }

    /// Order of bands: 31, 63, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz (-6...+6 dB)
    public static let xm6Profiles: [CuratedEQProfile] = [
        CuratedEQProfile(
            id: "clean-balanced",
            name: "Clean & Balanced",
            source: "r/sonyheadphones",
            subtitle: "Trims 63 Hz bloat, lifts mids & air",
            iconName: "sparkles",
            bands: [1, -3, 0, 0, 4, 2, 2, 3, 1, 5]
        ),
        CuratedEQProfile(
            id: "harman-neutral",
            name: "Harman Neutral",
            source: "RTINGS / Harman",
            subtitle: "Studio balance, tames warm low-mids",
            iconName: "waveform.path.ecg",
            bands: [1, 0, -2, -2, 1, 2, 3, 2, 1, 1]
        ),
        CuratedEQProfile(
            id: "hyper-v",
            name: "Hyper V-Shape",
            source: "YouTube / Community",
            subtitle: "Energetic pop, EDM & crisp highs",
            iconName: "bolt.fill",
            bands: [1, 1, -3, -3, 4, 2, 1, 6, 2, 6]
        ),
        CuratedEQProfile(
            id: "clear-vocals",
            name: "Clear Vocals",
            source: "r/sonyheadphones",
            subtitle: "Forward speech, acoustic & podcasts",
            iconName: "mic.fill",
            bands: [-2, -2, -1, 0, 1, 3, 4, 3, 1, 0]
        ),
        CuratedEQProfile(
            id: "deep-bass",
            name: "Punchy Bass",
            source: "Community Bass",
            subtitle: "Sub-bass slam without muddy mids",
            iconName: "speaker.wave.3.fill",
            bands: [5, 4, 2, -1, 0, 1, 1, 2, 1, 1]
        ),
        CuratedEQProfile(
            id: "flat",
            name: "Flat (0 dB)",
            source: "Reference",
            subtitle: "Uncolored 0 dB baseline",
            iconName: "minus",
            bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        ),
    ]
}
