import AppKit
import CoreGraphics
import PasswardsOrchestration

/// Watches for idle time, sleep, screen lock and screensaver, and asks the app to lock.
/// Idle detection uses CGEventSource (no Accessibility permission required).
/// `AutoLockDeadlines` decides when idle time or time in the background is over.
/// Conforms to `AutoLockService` (it already had onShouldLock/start/stop) so the
/// shared `AccountController` can drive it without knowing it's macOS-specific.
final class AutoLockMonitor: AutoLockService {
    var onShouldLock: (() -> Void)?
    private(set) var lockReason: LockReason?

    private var timer: Timer?
    private var observers: [any NSObjectProtocol] = []
    /// nil while stopped.
    private var deadlines: AutoLockDeadlines?

    var lockOnSleep: Bool {
        UserDefaults.standard.object(forKey: SettingsKeys.lockOnSleep) as? Bool ?? true
    }
    var lockOnScreensaver: Bool {
        UserDefaults.standard.object(forKey: SettingsKeys.lockOnScreensaver) as? Bool ?? true
    }
    /// When the Mac's screen is locked, or another user's session comes to the front.
    var lockOnScreenLock: Bool {
        UserDefaults.standard.object(forKey: SecureSettings.lockOnScreenLock) as? Bool ?? true
    }

    /// One switch used to cover both; the screen lock starts out with its value.
    static func splitScreenLockSetting(_ defaults: UserDefaults = .standard) {
        let done = "screenLockSettingSplit"
        guard !defaults.bool(forKey: done) else { return }
        defaults.set(true, forKey: done)
        if let both = defaults.object(forKey: SettingsKeys.lockOnScreensaver) as? Bool {
            defaults.set(both, forKey: SecureSettings.lockOnScreenLock)
        }
    }

    /// `idle` is system-wide: any input anywhere starts it again, as in 1Password's "Lock
    /// after the computer is idle for".
    private var now: AutoLockDeadlines.Moment {
        .init(idle: .seconds(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)))
    }

    func start() {
        stop()
        let now = now
        deadlines = AutoLockDeadlines(isActive: NSApp.isActive, at: now)
        scheduleCheck(after: now)

        let resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.deadlines?.resignedActive(at: self.now)
            }
        }
        // Before the app is in front: nothing can be done in it until the lock, and
        // `didBecomeActive` finds it locked and offers Touch ID.
        let becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let reason = self.deadlines?.becomesActive(at: self.now, LockSettings()) else { return }
                self.lock(reason)
            }
        }

        let workspace = NSWorkspace.shared.notificationCenter
        let system = DistributedNotificationCenter.default()
        observers = [
            resignObserver, becomeActiveObserver,
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() } // how long it has been idle by now
            },
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() } // the timer stood still
            },
            observe(workspace, NSWorkspace.willSleepNotification, .sleep, if: { $0.lockOnSleep }),
            observe(workspace, NSWorkspace.screensDidSleepNotification, .sleep, if: { $0.lockOnSleep }),
            observe(system, Notification.Name("com.apple.screensaver.didstart"), .screensaver, if: { $0.lockOnScreensaver }),
            // Locking the Mac screen (⌃⌘Q, hot corner, lid close) is a distinct
            // signal from the screensaver, and CGEventSource idle time does not
            // reliably advance while the screen is locked — so observe it directly.
            observe(system, Notification.Name("com.apple.screenIsLocked"), .screenLocked, if: { $0.lockOnScreenLock }),
            observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .screenLocked, if: { $0.lockOnScreenLock }),
        ]
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name, _ reason: LockReason, if isWanted: @escaping @MainActor (AutoLockMonitor) -> Bool
    ) -> any NSObjectProtocol {
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, isWanted(self) else { return }
                self.lock(reason)
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        deadlines = nil
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
    }

    private func scheduleCheck(after moment: AutoLockDeadlines.Moment) {
        timer?.invalidate()
        guard let next = deadlines?.nextCheck(after: moment, LockSettings()) else { return }
        let timer = Timer(timeInterval: next / .seconds(1), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func check() {
        let now = now
        if let reason = deadlines?.check(at: now, LockSettings()) { lock(reason) }
        scheduleCheck(after: now) // does nothing if that locked
    }

    private func lock(_ reason: LockReason) {
        lockReason = reason
        onShouldLock?()
    }
}
