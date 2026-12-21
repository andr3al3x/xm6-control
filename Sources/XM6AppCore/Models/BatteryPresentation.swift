import XM6Protocol

/// Urgency of a battery level, shared by every place that colours it.
public enum BatteryLevelBand: Equatable, Sendable {
    case normal
    case low
    case critical

    public init(level: Int) {
        switch level {
        case 41...: self = .normal
        case 21...40: self = .low
        default: self = .critical
        }
    }
}

extension BatteryStatus {
    /// `nil` when the headset reports it is not charging.
    public var chargingDescription: String? {
        switch isCharging {
        case true?: return "charging"
        case false?: return nil
        case nil: return "charging state unknown"
        }
    }
}
