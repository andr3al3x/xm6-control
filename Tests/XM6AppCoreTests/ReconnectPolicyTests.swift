import Testing
import XM6AppCore

@Suite("ReconnectPolicy")
struct ReconnectPolicyTests {
    private static func policy() -> ReconnectPolicy {
        ReconnectPolicy(delaysNanoseconds: [2, 5])
    }

    @Test("Drops and failed attempts back off through the delays and then wait")
    func backsOffThenWaits() {
        var policy = Self.policy()

        #expect(policy.handle(.dropped) == .retry(afterNanoseconds: 2))
        #expect(policy.handle(.attemptFailed) == .retry(afterNanoseconds: 5))
        #expect(policy.handle(.attemptFailed) == .wait)
    }

    @Test("A first appearance is tried at once")
    func firstAppearanceIsTriedAtOnce() {
        var policy = Self.policy()

        #expect(policy.handle(.deviceAppeared) == .retry(afterNanoseconds: 0))
        #expect(policy.handle(.attemptFailed) == .retry(afterNanoseconds: 2))
    }

    @Test("A link-up while a backoff retry is pending leaves that retry and the count alone")
    func appearanceDuringBackoffIsIgnored() {
        var policy = Self.policy()
        _ = policy.handle(.dropped)

        #expect(policy.handle(.deviceAppeared) == .wait)
        #expect(policy.handle(.attemptFailed) == .retry(afterNanoseconds: 5))
    }

    @Test("After exhaustion a link-up is tried once, after the first delay")
    func appearanceAfterExhaustionIsTriedAfterFirstDelay() {
        var policy = Self.policy()
        _ = policy.handle(.dropped)
        _ = policy.handle(.attemptFailed)
        _ = policy.handle(.attemptFailed)

        #expect(policy.handle(.deviceAppeared) == .retry(afterNanoseconds: 2))
        #expect(policy.handle(.deviceAppeared) == .wait)
        _ = policy.handle(.attemptStarted)
        #expect(policy.handle(.attemptFailed) == .retry(afterNanoseconds: 5))
        #expect(policy.handle(.attemptFailed) == .wait)
        #expect(policy.handle(.deviceAppeared) == .retry(afterNanoseconds: 2))
    }

    @Test("A stable connection restarts the backoff")
    func stabilityRestartsBackoff() {
        var policy = Self.policy()
        _ = policy.handle(.dropped)

        _ = policy.handle(.stable)

        #expect(policy.handle(.dropped) == .retry(afterNanoseconds: 2))
    }

    @Test("After a user disconnect nothing but a leave and reappearance restarts attempts")
    func userDisconnectHoldsUntilHeadsetReappears() {
        var policy = Self.policy()
        _ = policy.handle(.userDisconnected(headsetPresent: true))

        #expect(policy.handle(.dropped) == .stop)
        #expect(policy.handle(.attemptFailed) == .stop)
        #expect(policy.handle(.woke) == .stop)
        #expect(policy.handle(.deviceAppeared) == .stop)
        _ = policy.handle(.deviceDisappeared)
        #expect(policy.handle(.woke) == .stop)
        #expect(policy.handle(.deviceAppeared) == .retry(afterNanoseconds: 0))
    }

    @Test("A headset absent at the user disconnect only has to appear")
    func userDisconnectWithAbsentHeadset() {
        var policy = Self.policy()
        _ = policy.handle(.userDisconnected(headsetPresent: false))

        #expect(policy.handle(.woke) == .stop)
        #expect(policy.handle(.deviceAppeared) == .retry(afterNanoseconds: 0))
    }

    @Test("A user connect lifts the hold left by a user disconnect")
    func userConnectLiftsHold() {
        var policy = Self.policy()
        _ = policy.handle(.userDisconnected(headsetPresent: true))

        _ = policy.handle(.userConnected)

        #expect(policy.handle(.dropped) == .retry(afterNanoseconds: 2))
    }
}
