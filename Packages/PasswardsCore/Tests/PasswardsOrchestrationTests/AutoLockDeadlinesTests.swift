import Foundation
import Testing
@testable import PasswardsOrchestration

@Suite("When the vault locks by itself")
struct AutoLockDeadlinesTests {
    private let start = AutoLockDeadlines.Moment(clock: .now, awake: .now, idle: .zero)

    private func settings(idle: Int = 0, background: Int = 0) -> LockSettings {
        LockSettings(requirePasswordAfterHours: 0, idleMinutes: idle, backgroundMinutes: background,
                     onSleep: false, onScreenLock: false, onScreensaver: false)
    }
    /// `asleep`: how much of the time since the start the Mac slept.
    private func after(_ seconds: Double, idle: Double = 0, asleep: Double = 0) -> AutoLockDeadlines.Moment {
        .init(clock: start.clock.advanced(by: .seconds(seconds)), awake: start.awake.advanced(by: .seconds(seconds - asleep)),
              idle: .seconds(idle))
    }

    @Test("Returning to the app after the time in the background is up locks it first",
          arguments: [(59.9, nil), (60, .background), (65, .background), (7200, .background)] as [(Double, LockReason?)])
    func returnsLate(seconds: Double, expected: LockReason?) {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        deadlines.resignedActive(at: start)
        #expect(deadlines.becomesActive(at: after(seconds), settings(background: 1)) == expected)
        // In front, the time in the background no longer counts.
        #expect(deadlines.check(at: after(seconds + 600), settings(background: 1)) == nil)
    }

    @Test("Time asleep counts as time in the background")
    func asleepInBackground() {
        var deadlines = AutoLockDeadlines(isActive: false, at: start)
        #expect(deadlines.becomesActive(at: after(3600, asleep: 3595), settings(background: 5)) == .background)
    }

    @Test("Each time in the background counts for itself")
    func backgroundStartsAgain() {
        var deadlines = AutoLockDeadlines(isActive: false, at: start)
        #expect(deadlines.becomesActive(at: after(50), settings(background: 1)) == nil)
        deadlines.resignedActive(at: after(55))
        #expect(deadlines.check(at: after(100), settings(background: 1)) == nil)
        #expect(deadlines.becomesActive(at: after(114), settings(background: 1)) == nil)
        deadlines.resignedActive(at: after(120))
        #expect(deadlines.check(at: after(180), settings(background: 1)) == .background)
    }

    @Test("Without a limit nothing locks", arguments: [0, -1])
    func never(minutes: Int) {
        var deadlines = AutoLockDeadlines(isActive: false, at: start)
        let never = settings(idle: minutes, background: minutes)
        #expect(deadlines.check(at: after(86_400, idle: 86_400, asleep: 40_000), never) == nil)
        #expect(deadlines.becomesActive(at: after(90_000, asleep: 44_000), never) == nil)
        #expect(deadlines.nextCheck(after: after(90_000), never) == .seconds(10))
    }

    /// Between two checks, the first key press would otherwise start the idle time again.
    @Test("The next check comes exactly when the first limit is reached", arguments: [
        (idle: 0.0, inBackground: 0.0, next: 10.0), // at least this often, for changed settings
        (595, 0, 5), (595, 178, 2), (100, 177.5, 2.5), (100, 100, 10),
        (700, 200, 10), // nothing to lock: don't ask again and again
    ])
    func nextCheck(idle: Double, inBackground: Double, next: Double) {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        deadlines.resignedActive(at: after(1000 - inBackground))
        let result = deadlines.nextCheck(after: after(1000, idle: idle), settings(idle: 10, background: 3))
        #expect(result == .seconds(next))
    }

    @Test("Idle time locks at its limit", arguments: [(599.9, nil), (600, .idle)] as [(Double, LockReason?)])
    func idle(seconds: Double, expected: LockReason?) {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        #expect(deadlines.check(at: after(700, idle: seconds), settings(idle: 10)) == expected)
    }

    /// The key press that wakes the Mac starts the idle time again.
    @Test("A Mac that slept for the whole idle time locks when it is used again",
          arguments: [(599.0, nil), (600, .idle), (30_000, .idle)] as [(Double, LockReason?)], [false, true])
    func asleep(sleep: (seconds: Double, expected: LockReason?), isActivated: Bool) {
        let seconds = sleep.seconds
        var deadlines = AutoLockDeadlines(isActive: false, at: start)
        let awake = after(seconds + 3, idle: 0.5, asleep: seconds)
        let reason = isActivated ? deadlines.becomesActive(at: awake, settings(idle: 10)) : deadlines.check(at: awake, settings(idle: 10))
        #expect(reason == sleep.expected)
    }

    @Test("A Mac that wakes up now and then by itself was still not used")
    func shortWakes() {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        #expect(deadlines.check(at: after(255, idle: 5, asleep: 250), settings(idle: 10)) == nil)
        #expect(deadlines.check(at: after(510, idle: 10, asleep: 500), settings(idle: 10)) == nil)
        #expect(deadlines.check(at: after(765, idle: 0.5, asleep: 750), settings(idle: 10)) == .idle)
    }

    // MARK: Not used before, during and after a sleep (PW-07A)

    @Test("Idle time before a sleep and the sleep itself add up", arguments: [
        (idle: 40.0, asleep: 30.0, expected: .idle), (40, 20, .idle), (40, 19, nil), (0, 59, nil),
    ] as [(idle: Double, asleep: Double, expected: LockReason?)], [false, true])
    func idleThenAsleep(_ time: (idle: Double, asleep: Double, expected: LockReason?), isActivated: Bool) {
        var deadlines = AutoLockDeadlines(isActive: false, at: start)
        #expect(deadlines.check(at: after(100, idle: time.idle), settings(idle: 1)) == nil)
        // Woken by a key press, which starts the Mac's idle time again.
        let awake = after(100 + time.asleep + 0.5, idle: 0.4, asleep: time.asleep)
        #expect((isActivated ? deadlines.becomesActive(at: awake, settings(idle: 1)) : deadlines.check(at: awake, settings(idle: 1)))
                == time.expected)
    }

    @Test("They also add up if the Mac wakes without being used")
    func wakesUnused() {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        #expect(deadlines.check(at: after(20, idle: 20), settings(idle: 1)) == nil)
        #expect(deadlines.check(at: after(35, idle: 25, asleep: 10), settings(idle: 1)) == nil)
        #expect(deadlines.nextCheck(after: after(52, idle: 42, asleep: 10), settings(idle: 1)) == .seconds(8))
        #expect(deadlines.check(at: after(52, idle: 32, asleep: 20), settings(idle: 1)) == nil)
        #expect(deadlines.check(at: after(60, idle: 40, asleep: 20), settings(idle: 1)) == .idle)
    }

    @Test("Use after a sleep starts all of it again")
    func usedAfterSleep() {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        #expect(deadlines.check(at: after(30, idle: 30), settings(idle: 1)) == nil)
        #expect(deadlines.check(at: after(55, idle: 1, asleep: 20), settings(idle: 1)) == nil)
        #expect(deadlines.check(at: after(100, idle: 46, asleep: 20), settings(idle: 1)) == nil)
        #expect(deadlines.check(at: after(114, idle: 60, asleep: 20), settings(idle: 1)) == .idle)
    }

    @Test("A shorter limit doesn't lock while the Mac is being used")
    func shorterLimit() {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        #expect(deadlines.check(at: after(90, idle: 90), settings(idle: 10)) == nil)
        #expect(deadlines.check(at: after(95, idle: 1), settings(idle: 1)) == nil)
    }

    // MARK: A sleep nobody announced (PW-07B)

    /// `more`: idle after the last check, awake. Nobody can tell whether that was before the
    /// sleep or after it, or whether the Mac was used meanwhile, so all of it counts.
    @Test("Time between the last check and an unannounced sleep counts as unused", arguments: [
        (idle: 40.0, more: 9.0, asleep: 12.0, expected: .idle), (40, 7, 12, nil),
        (0, 9, 51.1, .idle), (0, 8, 51, nil), (5, 9, 46.1, .idle),
        (40, 19.6, 0.5, .idle), // however short the sleep
    ] as [(idle: Double, more: Double, asleep: Double, expected: LockReason?)], [false, true])
    func unannouncedSleep(_ time: (idle: Double, more: Double, asleep: Double, expected: LockReason?), isActivated: Bool) {
        var deadlines = AutoLockDeadlines(isActive: false, at: start)
        #expect(deadlines.check(at: after(100, idle: time.idle), settings(idle: 1)) == nil)
        let awake = after(100 + time.more + time.asleep + 0.2, idle: 0.2, asleep: time.asleep)
        #expect((isActivated ? deadlines.becomesActive(at: awake, settings(idle: 1)) : deadlines.check(at: awake, settings(idle: 1)))
                == time.expected)
    }

    @Test("Idle time after the last use belongs to the next stretch only")
    func idleAgainAfterWaking() {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        #expect(deadlines.check(at: after(100, idle: 10), settings(idle: 1)) == nil)
        #expect(deadlines.check(at: after(150.5, idle: 18, asleep: 30), settings(idle: 1)) == nil)
    }

    @Test("A Mac in use stays open through short sleeps, and a tiny difference between the clocks is no sleep")
    func inUse() {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        for round in 1...20 {
            let (end, asleep) = (Double(round) * 50, Double(round) * 40)
            #expect(deadlines.check(at: after(end, idle: 0.3, asleep: asleep), settings(idle: 1)) == nil)
        }
        #expect(deadlines.check(at: after(1050, idle: 50.3, asleep: 800), settings(idle: 1)) == nil)
        #expect(deadlines.check(at: after(1059.5, idle: 9.4, asleep: 800), settings(idle: 1)) == nil)
        #expect(deadlines.check(at: after(1109, idle: 58.9, asleep: 800), settings(idle: 1)) == nil)
        #expect(deadlines.check(at: after(1110.5, idle: 0.1, asleep: 800.002), settings(idle: 1)) == nil)
    }

    @Test("Short sleeps with use in between don't add up")
    func usedBetweenSleeps() {
        var deadlines = AutoLockDeadlines(isActive: true, at: start)
        for round in 1...5 {
            let end = Double(round) * 310
            #expect(deadlines.check(at: after(end, idle: 1, asleep: Double(round) * 300), settings(idle: 10)) == nil)
        }
    }

    /// A fingerprint is no input, so the Mac's idle time goes on.
    @Test("Unlocking counts as use")
    func unlockedAfterIdleTime() {
        var deadlines = AutoLockDeadlines(isActive: false, at: after(0, idle: 3600))
        #expect(deadlines.becomesActive(at: after(1, idle: 3601), settings(idle: 10)) == nil)
        #expect(deadlines.nextCheck(after: after(595, idle: 4195), settings(idle: 10)) == .seconds(5))
        #expect(deadlines.check(at: after(599, idle: 4199), settings(idle: 10)) == nil)
        #expect(deadlines.check(at: after(600, idle: 4200), settings(idle: 10)) == .idle)
    }

    /// macOS can hold back the timer of an app in the background.
    @Test("A late check doesn't lock while the Mac is being used")
    func lateCheck() {
        var deadlines = AutoLockDeadlines(isActive: false, at: start)
        #expect(deadlines.check(at: after(900, idle: 2), settings(idle: 10)) == nil)
    }
}
