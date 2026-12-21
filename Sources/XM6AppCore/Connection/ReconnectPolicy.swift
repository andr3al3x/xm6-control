/// Decides whether a lost or failed headset connection is retried. Holds no timers or devices:
/// the caller reports events about the target headset and schedules what comes back.
///
/// After a user disconnect nothing is retried until the user connects again, or the headset
/// leaves the Bluetooth link and then reappears. A headset already absent at the time of the
/// disconnect only has to reappear.
///
/// Only a stable connection, a user connect or a wake restarts the backoff. A headset appearing
/// leaves a pending backoff retry alone; with none pending it is tried at once, or after the first
/// delay once every delay has been used.
public struct ReconnectPolicy: Sendable {
    public enum Event: Equatable, Sendable {
        case attemptStarted
        case userConnected
        case userDisconnected(headsetPresent: Bool)
        case dropped
        case attemptFailed
        /// The connection stayed up long enough for the backoff to start over.
        case stable
        case deviceAppeared
        case deviceDisappeared
        case woke
    }

    public enum Decision: Equatable, Sendable {
        case retry(afterNanoseconds: UInt64)
        /// Nothing to schedule; a later event may start an attempt.
        case wait
        /// Held by a user disconnect.
        case stop
    }

    private enum UserHold {
        case none
        case untilHeadsetLeaves
        case untilHeadsetAppears
    }

    private let delaysNanoseconds: [UInt64]
    public private(set) var attempt = 0
    private var hold = UserHold.none
    private var isRetryPending = false

    public init(delaysNanoseconds: [UInt64]) {
        self.delaysNanoseconds = delaysNanoseconds
    }

    public mutating func handle(_ event: Event) -> Decision {
        switch event {
        case .attemptStarted:
            isRetryPending = false
        case .userConnected:
            hold = .none
            attempt = 0
            isRetryPending = false
        case .userDisconnected(let headsetPresent):
            hold = headsetPresent ? .untilHeadsetLeaves : .untilHeadsetAppears
            isRetryPending = false
        case .dropped, .attemptFailed:
            return nextRetry()
        case .stable:
            attempt = 0
        case .deviceAppeared:
            if hold != .untilHeadsetLeaves {
                hold = .none
                return retryOnAppearance()
            }
        case .deviceDisappeared:
            if hold == .untilHeadsetLeaves {
                hold = .untilHeadsetAppears
            }
        case .woke:
            if hold == .none {
                return restart()
            }
        }
        return hold == .none ? .wait : .stop
    }

    private mutating func restart() -> Decision {
        attempt = 0
        isRetryPending = false
        return .retry(afterNanoseconds: 0)
    }

    private mutating func retryOnAppearance() -> Decision {
        guard !isRetryPending else { return .wait }
        guard attempt >= delaysNanoseconds.count, let delay = delaysNanoseconds.first else {
            return .retry(afterNanoseconds: 0)
        }
        // Delayed and marked pending, so a link that keeps coming up cannot retry back to back.
        attempt = delaysNanoseconds.count - 1
        isRetryPending = true
        return .retry(afterNanoseconds: delay)
    }

    private mutating func nextRetry() -> Decision {
        guard hold == .none else { return .stop }
        isRetryPending = attempt < delaysNanoseconds.count
        guard isRetryPending else { return .wait }
        let delay = delaysNanoseconds[attempt]
        attempt += 1
        return .retry(afterNanoseconds: delay)
    }
}
