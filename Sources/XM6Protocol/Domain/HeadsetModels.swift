import Foundation

/// Sony MDR V2 NC/ASM wire format variant.
public enum NCASMFormat: UInt8, Equatable, Hashable, Sendable {
    /// Seamless NC/ASM V2 with Auto Ambient Sound (WH-1000XM6, 9-byte payload).
    case xm6 = 0x19
    /// Legacy V2 NC/ASM (WH-1000XM4 / ULT WEAR, 7-byte payload).
    case legacyV2 = 0x17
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

/// Sony MDR V2 Equalizer preset identifiers (preserves unknown wire values).
public enum EQPreset: Equatable, Hashable, Identifiable, Sendable {
    case off
    case bright
    case excited
    case mellow
    case relaxed
    case vocal
    case trebleBoost
    case bassBoost
    case speech
    case custom1
    case custom2
    case manual
    case unknown(UInt8)

    public static let knownCases: [EQPreset] = [
        .off, .bright, .excited, .mellow, .relaxed, .vocal,
        .trebleBoost, .bassBoost, .speech, .custom1, .custom2, .manual,
    ]

    public init(wireByte: UInt8) {
        switch wireByte {
        case 0x00: self = .off
        case 0x01: self = .bright
        case 0x02: self = .excited
        case 0x03: self = .mellow
        case 0x04: self = .relaxed
        case 0x05: self = .vocal
        case 0x06: self = .trebleBoost
        case 0x07: self = .bassBoost
        case 0x08: self = .speech
        case 0xA0: self = .custom1
        case 0xA1: self = .custom2
        case 0xA2: self = .manual
        default: self = .unknown(wireByte)
        }
    }

    public var wireByte: UInt8 {
        switch self {
        case .off: return 0x00
        case .bright: return 0x01
        case .excited: return 0x02
        case .mellow: return 0x03
        case .relaxed: return 0x04
        case .vocal: return 0x05
        case .trebleBoost: return 0x06
        case .bassBoost: return 0x07
        case .speech: return 0x08
        case .custom1: return 0xA0
        case .custom2: return 0xA1
        case .manual: return 0xA2
        case .unknown(let raw): return raw
        }
    }

    public var id: UInt8 { wireByte }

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
        case .unknown(let raw): return String(format: "Preset 0x%02X", raw)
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

/// Auto Power Off behavior (preserves unknown wire values).
public enum AutoPowerOffMode: Equatable, Hashable, Identifiable, Sendable {
    case offWhenRemoved
    case offAfter5Min
    case offAfter30Min
    case offAfter60Min
    case offAfter180Min
    case doNotTurnOff
    case unknown(UInt8)

    public static let knownCases: [AutoPowerOffMode] = [
        .offWhenRemoved, .offAfter5Min, .offAfter30Min, .offAfter60Min, .offAfter180Min, .doNotTurnOff,
    ]

    public init(wireByte: UInt8) {
        switch wireByte {
        case 0x00: self = .offWhenRemoved
        case 0x01: self = .offAfter5Min
        case 0x02: self = .offAfter30Min
        case 0x03: self = .offAfter60Min
        case 0x04: self = .offAfter180Min
        case 0x11: self = .doNotTurnOff
        default: self = .unknown(wireByte)
        }
    }

    public var wireByte: UInt8 {
        switch self {
        case .offWhenRemoved: return 0x00
        case .offAfter5Min: return 0x01
        case .offAfter30Min: return 0x02
        case .offAfter60Min: return 0x03
        case .offAfter180Min: return 0x04
        case .doNotTurnOff: return 0x11
        case .unknown(let raw): return raw
        }
    }

    public var id: UInt8 { wireByte }

    public var displayName: String {
        switch self {
        case .offWhenRemoved: return "When Taken Off"
        case .offAfter5Min: return "After 5 min"
        case .offAfter30Min: return "After 30 min"
        case .offAfter60Min: return "After 60 min"
        case .offAfter180Min: return "After 3 hours"
        case .doNotTurnOff: return "Do Not Turn Off"
        case .unknown(let raw): return String(format: "Mode 0x%02X", raw)
        }
    }
}

/// Additional WH-1000XM6 smart & sound settings. Unsynced fields remain `nil`.
public struct SmartFeaturesState: Equatable, Sendable {
    public var dseeExtremeEnabled: Bool?
    public var speakToChatEnabled: Bool?
    public var multipointEnabled: Bool?
    public var connectedDevices: [String]
    public var pauseWhenTakenOff: Bool?
    public var autoPowerOff: AutoPowerOffMode?

    public init(
        dseeExtremeEnabled: Bool? = nil,
        speakToChatEnabled: Bool? = nil,
        multipointEnabled: Bool? = nil,
        connectedDevices: [String] = [],
        pauseWhenTakenOff: Bool? = nil,
        autoPowerOff: AutoPowerOffMode? = nil
    ) {
        self.dseeExtremeEnabled = dseeExtremeEnabled
        self.speakToChatEnabled = speakToChatEnabled
        self.multipointEnabled = multipointEnabled
        self.connectedDevices = connectedDevices
        self.pauseWhenTakenOff = pauseWhenTakenOff
        self.autoPowerOff = autoPowerOff
    }
}

/// Complete domain snapshot of the headset state.
/// Telemetry and settings start as `nil` until confirmed by the headset (or pending user command).
public struct HeadsetState: Equatable, Sendable {
    public var deviceName: String?
    public var firmwareVersion: String?
    public var audioCodec: AudioCodec?
    public var battery: BatteryStatus?
    public var noiseControl: NoiseControlMode?
    public var lastAmbientLevel: Int
    public var lastFocusOnVoice: Bool
    public var lastAutoAmbient: Bool
    public var equalizer: EqualizerState?
    public var smartFeatures: SmartFeaturesState

    public init(
        deviceName: String? = nil,
        firmwareVersion: String? = nil,
        audioCodec: AudioCodec? = nil,
        battery: BatteryStatus? = nil,
        noiseControl: NoiseControlMode? = nil,
        lastAmbientLevel: Int = 15,
        lastFocusOnVoice: Bool = false,
        lastAutoAmbient: Bool = false,
        equalizer: EqualizerState? = nil,
        smartFeatures: SmartFeaturesState = SmartFeaturesState()
    ) {
        self.deviceName = deviceName
        self.firmwareVersion = firmwareVersion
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
    case frameTooLarge(maxBytes: Int)
    case invalidDelimiters
    case invalidEscapeSequence(byte: UInt8)
    case invalidSequenceNumber(UInt8)
    case lengthMismatch(declared: Int, actual: Int)
    case checksumMismatch(expected: UInt8, actual: UInt8)
    case unknownDataType(UInt8)
    case malformedPayload(command: UInt8, detail: String)
    case ackTimeout(command: UInt8)

    public var errorDescription: String? {
        switch self {
        case .frameTooShort(let actual):
            return "Frame too short (\(actual) bytes)"
        case .frameTooLarge(let maxBytes):
            return "Frame exceeded maximum buffer size (\(maxBytes) bytes)"
        case .invalidDelimiters:
            return "Frame missing 0x3E start or 0x3C end delimiter"
        case .invalidEscapeSequence(let byte):
            return String(format: "Invalid escape sequence 0x3D 0x%02X", byte)
        case .invalidSequenceNumber(let raw):
            return String(format: "Invalid sequence bit 0x%02X (expected 0 or 1)", raw)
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
