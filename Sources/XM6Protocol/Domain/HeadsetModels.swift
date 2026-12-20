import Foundation

/// Known Sony MDR V2 / WH-1000XM6 Bluetooth RFCOMM service UUIDs.
public enum SonyBluetoothConstants {
    /// Primary XM6 MDR V2 service UUID observed on macOS IOBluetooth.
    public static let xm6ServiceUUID = "956C7B26-D49A-4BA8-B03F-B17D393CB6E2"
    /// Alternate Sony MDR V2 service UUID.
    public static let mdrV2ServiceUUID = "956C7B26-B496-4447-AD7B-3A47900D8C86"
    /// Broader Sony MDR service UUID container.
    public static let mdrLegacyServiceUUID = "96CC203E-5068-46AD-B32D-E316F5E069BA"

    public static let candidateServiceUUIDs: [String] = [
        xm6ServiceUUID,
        mdrV2ServiceUUID,
        mdrLegacyServiceUUID,
    ]

    /// Standard RFCOMM channel for WH-1000XM6 control stream when SDP omits or differs.
    public static let defaultRFCOMMChannelID: UInt8 = 9
}

/// Represents a paired Bluetooth device candidate.
public struct BluetoothDeviceInfo: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let address: String
    public let isConnected: Bool

    public init(id: String, name: String, address: String, isConnected: Bool) {
        self.id = id
        self.name = name
        self.address = address
        self.isConnected = isConnected
    }

    /// Heuristic match for Sony WH-1000XM6 (or compatible Sony MDR V2 headphones).
    public var isLikelyXM6: Bool {
        let upper = name.uppercased()
        return upper.contains("XM6") || upper.contains("WH-1000XM6") || upper.contains("YY2984")
    }

    public var isLikelySonyHeadset: Bool {
        let upper = name.uppercased()
        return isLikelyXM6
            || upper.contains("WH-1000X")
            || upper.contains("WF-1000X")
            || upper.contains("ULT WEAR")
            || upper.contains("SONY")
    }
}

/// Connection lifecycle for the headset session.
public enum ConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(deviceName: String)
    case handshaking(deviceName: String)
    case connected(deviceName: String)
    case failed(reason: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .connecting, .handshaking: return true
        default: return false
        }
    }

    public var statusLabel: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .connecting(let name): return "Connecting to \(name)…"
        case .handshaking(let name): return "Syncing \(name)…"
        case .connected(let name): return name
        case .failed(let reason): return "Error: \(reason)"
        }
    }
}

/// Noise Control mode — invalid combinations are unrepresentable.
public enum NoiseControlMode: Equatable, Sendable {
    case noiseCanceling
    case ambientSound(level: Int, focusOnVoice: Bool, autoAmbient: Bool = false)
    case off

    public static let minAmbientLevel = 1
    public static let maxAmbientLevel = 20

    public static func clampedAmbientLevel(_ level: Int) -> Int {
        min(max(level, minAmbientLevel), maxAmbientLevel)
    }

    public var kind: NoiseControlKind {
        switch self {
        case .noiseCanceling: return .noiseCanceling
        case .ambientSound: return .ambientSound
        case .off: return .off
        }
    }
}

public enum NoiseControlKind: String, CaseIterable, Identifiable, Sendable {
    case noiseCanceling = "ANC"
    case ambientSound = "Ambient"
    case off = "Off"

    public var id: String { rawValue }
}

/// Battery telemetry reported by the headset.
public struct BatteryStatus: Equatable, Sendable {
    public let level: Int // 0...100
    public let isCharging: Bool

    public init(level: Int, isCharging: Bool) {
        self.level = min(max(level, 0), 100)
        self.isCharging = isCharging
    }
}

/// Active Bluetooth audio codec reported by Sony MDR V2 (`0x13 0x02` / `0x15 0x02`).
public enum AudioCodec: Equatable, Sendable {
    case unsettled
    case sbc
    case aac
    case ldac
    case aptX
    case aptXHD
    case lc3
    case unknown(UInt8)

    public init(wireByte: UInt8) {
        switch wireByte {
        case 0x00: self = .unsettled
        case 0x01: self = .sbc
        case 0x02: self = .aac
        case 0x10: self = .ldac
        case 0x20: self = .aptX
        case 0x21: self = .aptXHD
        case 0x30: self = .lc3
        default: self = .unknown(wireByte)
        }
    }

    public var displayName: String? {
        switch self {
        case .unsettled: return nil
        case .sbc: return "SBC"
        case .aac: return "AAC"
        case .ldac: return "LDAC"
        case .aptX: return "aptX"
        case .aptXHD: return "aptX HD"
        case .lc3: return "LC3"
        case .unknown(let raw): return String(format: "0x%02X", raw)
        }
    }
}

/// Sony MDR V2 Equalizer preset identifiers.
public enum EQPreset: UInt8, CaseIterable, Identifiable, Sendable {
    case off = 0x00
    case bright = 0x01
    case excited = 0x02
    case mellow = 0x03
    case relaxed = 0x04
    case vocal = 0x05
    case trebleBoost = 0x06
    case bassBoost = 0x07
    case speech = 0x08
    case custom1 = 0xA0
    case custom2 = 0xA1
    case manual = 0xA2

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .bright: return "Bright"
        case .excited: return "Excited"
        case .mellow: return "Mellow"
        case .relaxed: return "Relaxed"
        case .vocal: return "Vocal"
        case .trebleBoost: return "Treble Boost"
        case .bassBoost: return "Bass Boost"
        case .speech: return "Speech"
        case .custom1: return "Custom 1"
        case .custom2: return "Custom 2"
        case .manual: return "Manual"
        }
    }

    public var isCustom: Bool {
        switch self {
        case .custom1, .custom2, .manual: return true
        default: return false
        }
    }
}

/// 10-band equalizer state for WH-1000XM6.
/// Gains are represented in signed steps (-6...+6), encoded as 0...12 on the wire.
public struct EqualizerState: Equatable, Sendable {
    public static let bandLabels: [String] = [
        "31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k",
    ]
    public static let bandCount = 10
    public static let minGain = -6
    public static let maxGain = 6
    public static let wireZeroOffset = 6

    public var preset: EQPreset
    public var bands: [Int]

    public init(preset: EQPreset = .off, bands: [Int] = Array(repeating: 0, count: 10)) {
        self.preset = preset
        if bands.count == Self.bandCount {
            self.bands = bands.map { Self.clampedGain($0) }
        } else {
            var normalized = Array(repeating: 0, count: Self.bandCount)
            for idx in 0..<min(bands.count, Self.bandCount) {
                normalized[idx] = Self.clampedGain(bands[idx])
            }
            self.bands = normalized
        }
    }

    public static func clampedGain(_ gain: Int) -> Int {
        min(max(gain, minGain), maxGain)
    }

    public var wireBands: [UInt8] {
        bands.map { UInt8(Self.clampedGain($0) + Self.wireZeroOffset) }
    }

    public static func fromWireBands(_ raw: [UInt8]) -> [Int] {
        raw.map { clampedGain(Int($0) - wireZeroOffset) }
    }
}

/// Curated 10-band EQ profiles tailored for the Sony WH-1000XM6 sound signature.
/// Applied to the headset via `Custom 1` (`0xA0`) with all 10 bands.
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
        self.bands = EqualizerState(preset: .custom1, bands: bands).bands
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

/// Auto Power Off behavior.
public enum AutoPowerOffMode: UInt8, CaseIterable, Identifiable, Sendable {
    case offWhenRemoved = 0x00
    case offAfter5Min = 0x01
    case offAfter30Min = 0x02
    case offAfter60Min = 0x03
    case offAfter180Min = 0x04
    case doNotTurnOff = 0x11

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .offWhenRemoved: return "When Taken Off"
        case .offAfter5Min: return "After 5 min"
        case .offAfter30Min: return "After 30 min"
        case .offAfter60Min: return "After 60 min"
        case .offAfter180Min: return "After 3 hours"
        case .doNotTurnOff: return "Do Not Turn Off"
        }
    }
}

/// Additional WH-1000XM6 smart & sound settings.
public struct SmartFeaturesState: Equatable, Sendable {
    public var dseeExtremeEnabled: Bool
    public var speakToChatEnabled: Bool
    public var multipointEnabled: Bool
    public var pauseWhenTakenOff: Bool
    public var autoPowerOff: AutoPowerOffMode

    public init(
        dseeExtremeEnabled: Bool = false,
        speakToChatEnabled: Bool = false,
        multipointEnabled: Bool = true,
        pauseWhenTakenOff: Bool = true,
        autoPowerOff: AutoPowerOffMode = .offWhenRemoved
    ) {
        self.dseeExtremeEnabled = dseeExtremeEnabled
        self.speakToChatEnabled = speakToChatEnabled
        self.multipointEnabled = multipointEnabled
        self.pauseWhenTakenOff = pauseWhenTakenOff
        self.autoPowerOff = autoPowerOff
    }
}

/// Complete domain snapshot of the headset state.
public struct HeadsetState: Equatable, Sendable {
    public var deviceName: String?
    public var firmwareVersion: String?
    public var protocolVersion: UInt32?
    public var audioCodec: AudioCodec?
    public var battery: BatteryStatus?
    public var noiseControl: NoiseControlMode
    public var lastAmbientLevel: Int
    public var lastFocusOnVoice: Bool
    public var lastAutoAmbient: Bool
    public var equalizer: EqualizerState
    public var smartFeatures: SmartFeaturesState

    public init(
        deviceName: String? = nil,
        firmwareVersion: String? = nil,
        protocolVersion: UInt32? = nil,
        audioCodec: AudioCodec? = nil,
        battery: BatteryStatus? = nil,
        noiseControl: NoiseControlMode = .noiseCanceling,
        lastAmbientLevel: Int = 15,
        lastFocusOnVoice: Bool = false,
        lastAutoAmbient: Bool = false,
        equalizer: EqualizerState = EqualizerState(),
        smartFeatures: SmartFeaturesState = SmartFeaturesState()
    ) {
        self.deviceName = deviceName
        self.firmwareVersion = firmwareVersion
        self.protocolVersion = protocolVersion
        self.audioCodec = audioCodec
        self.battery = battery
        self.noiseControl = noiseControl
        self.lastAmbientLevel = NoiseControlMode.clampedAmbientLevel(lastAmbientLevel)
        self.lastFocusOnVoice = lastFocusOnVoice
        self.lastAutoAmbient = lastAutoAmbient
        self.equalizer = equalizer
        self.smartFeatures = smartFeatures
    }
}

/// Structured protocol errors — never swallowed silently.
public enum ProtocolError: Error, Equatable, LocalizedError, Sendable {
    case frameTooShort(actual: Int)
    case invalidDelimiters
    case invalidEscapeSequence(byte: UInt8)
    case lengthMismatch(declared: Int, actual: Int)
    case checksumMismatch(expected: UInt8, actual: UInt8)
    case unknownDataType(UInt8)
    case malformedPayload(command: UInt8, detail: String)
    case ackTimeout(command: UInt8)

    public var errorDescription: String? {
        switch self {
        case .frameTooShort(let actual):
            return "Frame too short (\(actual) bytes)"
        case .invalidDelimiters:
            return "Frame missing 0x3E start or 0x3C end delimiter"
        case .invalidEscapeSequence(let byte):
            return String(format: "Invalid escape sequence 0x3D 0x%02X", byte)
        case .lengthMismatch(let declared, let actual):
            return "Payload length mismatch: header declared \(declared), got \(actual)"
        case .checksumMismatch(let expected, let actual):
            return String(format: "Checksum mismatch: expected 0x%02X, got 0x%02X", expected, actual)
        case .unknownDataType(let raw):
            return String(format: "Unknown MDR data type 0x%02X", raw)
        case .malformedPayload(let command, let detail):
            return String(format: "Malformed payload for 0x%02X: %@", command, detail)
        case .ackTimeout(let command):
            return String(format: "Timed out waiting for ACK on command 0x%02X", command)
        }
    }
}
