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
    /// The last unlock. It counts as use: a fingerprint is no input, so `idle` goes on.
    private let started: SuspendingClock.Instant
    private var last: Moment
    /// How long the Mac has slept since it was last used. The key press that wakes it starts
    /// `idle` again, so that alone wouldn't tell.
    private var asleep = Duration.zero

    public init(isActive: Bool, at moment: Moment) {
        backgroundSince = isActive ? nil : moment.clock
        started = moment.awake
        last = moment
    }

    private func idle(at moment: Moment) -> Duration { min(moment.idle, started.duration(to: moment.awake)) }

    public mutating func resignedActive(at moment: Moment) { backgroundSince = moment.clock }

    /// Why the vault has to be locked before the app is in front, if it has to.
    public mutating func becomesActive(at moment: Moment, _ settings: LockSettings) -> LockReason? {
        defer { backgroundSince = nil }
        return check(at: moment, settings)
    }

    public mutating func check(at moment: Moment, _ settings: LockSettings) -> LockReason? {
        let awake = last.awake.duration(to: moment.awake)
        asleep += last.clock.duration(to: moment.clock) - awake
        let unused = max(idle(at: moment), asleep)
        if moment.idle < awake { asleep = .zero } // used since the last check
        last = moment
        if settings.idleMinutes > 0, unused >= .seconds(settings.idleMinutes * 60) { return .idle }
        if settings.backgroundMinutes > 0, let backgroundSince,
           backgroundSince.duration(to: moment.clock) >= .seconds(settings.backgroundMinutes * 60) { return .background }
        return nil
    }

    /// Exactly when a limit is reached, or the next key press or return to the app could
    /// come first. At least every 10 seconds, because the settings can change.
    public func nextCheck(after moment: Moment, _ settings: LockSettings) -> Duration {
        var left: [Duration] = [.seconds(10)]
        if settings.idleMinutes > 0 { left.append(.seconds(settings.idleMinutes * 60) - idle(at: moment)) }
        if settings.backgroundMinutes > 0, let backgroundSince {
            left.append(.seconds(settings.backgroundMinutes * 60) - backgroundSince.duration(to: moment.clock))
        }
        return left.filter { $0 > .zero }.min()! // what is over has been reported already
    }
}
