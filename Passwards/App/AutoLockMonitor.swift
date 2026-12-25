import AppKit
import CoreGraphics
import PasswardsOrchestration

/// Watches for idle time, sleep, screen lock and screensaver, and asks the app to lock.
/// Idle detection uses CGEventSource (no Accessibility permission required).
/// Conforms to `AutoLockService` (it already had onShouldLock/start/stop) so the
/// shared `AccountController` can drive it without knowing it's macOS-specific.
final class AutoLockMonitor: AutoLockService {
    var onShouldLock: (() -> Void)?
    private(set) var lockReason: LockReason?

    private var timer: Timer?
    private var observers: [any NSObjectProtocol] = []

    var idleMinutes: Int {
        UserDefaults.standard.object(forKey: SettingsKeys.idleLockMinutes) as? Int ?? 10
    }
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

    /// Lock after Passwards has been in the background this many minutes
    /// (0 = never). Unlike idle, this fires while you're busy in another app.
    var backgroundMinutes: Int {
        UserDefaults.standard.object(forKey: SettingsKeys.lockWhenBackgroundMinutes) as? Int ?? 0
    }

    /// When the app last resigned active; nil while frontmost.
    private var backgroundSince: Date?

    func start() {
        stop()
        backgroundSince = NSApp.isActive ? nil : Date()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        let resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.backgroundSince = Date() }
        }
        let becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.backgroundSince = nil }
        }

        let workspace = NSWorkspace.shared.notificationCenter
        let system = DistributedNotificationCenter.default()
        observers = [
            resignObserver, becomeActiveObserver,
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
        backgroundSince = nil
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
    }

    private func tick() {
        // System-wide idle (resets on any input, anywhere) — like 1Password's
        // "Lock after the computer is idle for".
        if idleMinutes > 0 {
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            if idle >= Double(idleMinutes * 60) {
                lock(.idle)
                return
            }
        }
        // Time spent in the background — fires even while you're active in
        // another app (e.g. your browser).
        if backgroundMinutes > 0, let since = backgroundSince,
           Date().timeIntervalSince(since) >= Double(backgroundMinutes * 60) {
            lock(.background)
        }
    }

    private func lock(_ reason: LockReason) {
        lockReason = reason
        onShouldLock?()
    }
}
