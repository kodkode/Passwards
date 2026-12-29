import Foundation

/// Decides when the vault has been left alone for too long. Kept apart from the Mac's
/// events, so it can be tested: the app reports what happens and asks at the time it gets
/// from `nextCheck`, or sooner.
public struct AutoLockDeadlines: Sendable {
    public struct Moment: Sendable {
        /// Goes on while the Mac sleeps, and doesn't follow changes of the date.
        var clock: ContinuousClock.Instant
        /// Stands still while the Mac sleeps.
        var awake: SuspendingClock.Instant
        /// Since the last input anywhere on the Mac.
        var idle: Duration

        public init(clock: ContinuousClock.Instant = .now, awake: SuspendingClock.Instant = .now, idle: Duration) {
            (self.clock, self.awake, self.idle) = (clock, awake, idle)
        }
    }

    /// nil while the app is in front.
    private var backgroundSince: ContinuousClock.Instant?
    private var last: Moment
    /// Up to `last`: how long the Mac hasn't been used, awake or asleep. Starts with the
    /// unlock, which counts as use: a fingerprint is no input, so `idle` goes on.
    /// nil until the first check after the unlock.
    private var unused: Duration?

    public init(isActive: Bool, at moment: Moment) {
        backgroundSince = isActive ? nil : moment.clock
        last = moment
    }

    /// How long the Mac hasn't been used, and how long it hadn't when it was used after a
    /// sleep: the key press that wakes it starts `idle` again, and hides all the time before.
    private func inactivity(at moment: Moment) -> (now: Duration, beforeWaking: Duration) {
        let awake = last.awake.duration(to: moment.awake)
        let asleep = last.clock.duration(to: moment.clock) - awake
        guard moment.idle < awake else { return ((unused ?? .zero) + asleep + awake, .zero) }
        // The two clocks are read one after the other, so they never agree exactly.
        guard asleep > .milliseconds(100) else { return (moment.idle, .zero) }
        // Not every sleep is announced, and only the last use is known. So the time awake
        // before it counts as unused: rather lock too early than too late. Whoever has just
        // unlocked is at the Mac, though.
        guard let unused else { return (moment.idle, asleep) }
        return (moment.idle, unused + asleep + awake - moment.idle)
    }

    public mutating func resignedActive(at moment: Moment) { backgroundSince = moment.clock }

    /// Why the vault has to be locked before the app is in front, if it has to.
    public mutating func becomesActive(at moment: Moment, _ settings: LockSettings) -> LockReason? {
        defer { backgroundSince = nil }
        return check(at: moment, settings)
    }

    /// Also to be called right before the Mac sleeps and after it wakes, so that little time
    /// is left of which it isn't known whether the Mac was used. The same goes for the time
    /// right after an unlock.
    public mutating func check(at moment: Moment, _ settings: LockSettings) -> LockReason? {
        let inactivity = inactivity(at: moment)
        (unused, last) = (inactivity.now, moment)
        if settings.idleMinutes > 0, max(inactivity.now, inactivity.beforeWaking) >= .seconds(settings.idleMinutes * 60) { return .idle }
        if settings.backgroundMinutes > 0, let backgroundSince,
           backgroundSince.duration(to: moment.clock) >= .seconds(settings.backgroundMinutes * 60) { return .background }
        return nil
    }

    /// Exactly when a limit is reached, or the next key press or return to the app could
    /// come first. At least every 10 seconds, because the settings can change.
    public func nextCheck(after moment: Moment, _ settings: LockSettings) -> Duration {
        var left: [Duration] = [.seconds(10)]
        if settings.idleMinutes > 0 { left.append(.seconds(settings.idleMinutes * 60) - inactivity(at: moment).now) }
        if settings.backgroundMinutes > 0, let backgroundSince {
            left.append(.seconds(settings.backgroundMinutes * 60) - backgroundSince.duration(to: moment.clock))
        }
        return left.filter { $0 > .zero }.min()! // what is over has been reported already
    }
}
