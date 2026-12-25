import Foundation

/// When the vault locks by itself, and how long Touch ID may stand in for the
/// password. The one place that knows the defaults.
public struct LockSettings: Equatable, Sendable {
    /// 0 means never.
    public var requirePasswordAfterHours: Int
    /// 0 means never.
    public var idleMinutes: Int
    /// 0 means never.
    public var backgroundMinutes: Int
    public var onSleep: Bool
    public var onScreenLock: Bool
    public var onScreensaver: Bool

    public init(requirePasswordAfterHours: Int, idleMinutes: Int, backgroundMinutes: Int, onSleep: Bool, onScreenLock: Bool, onScreensaver: Bool) {
        self.requirePasswordAfterHours = requirePasswordAfterHours
        self.idleMinutes = idleMinutes
        self.backgroundMinutes = backgroundMinutes
        self.onSleep = onSleep
        self.onScreenLock = onScreenLock
        self.onScreensaver = onScreensaver
    }

    public init(from defaults: UserDefaults = .standard) {
        func int(_ key: String, _ fallback: Int) -> Int { defaults.object(forKey: key) as? Int ?? fallback }
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        let screensaver = bool(SettingsKeys.lockOnScreensaver, true)
        self.init(
            requirePasswordAfterHours: int(SettingsKeys.requirePasswordAfterHours, 72),
            idleMinutes: int(SettingsKeys.idleLockMinutes, 10),
            backgroundMinutes: int(SettingsKeys.lockWhenBackgroundMinutes, 0),
            onSleep: bool(SettingsKeys.lockOnSleep, true),
            // The screensaver switch used to cover locking the screen as well.
            onScreenLock: bool(SettingsKeys.lockOnScreenLock, screensaver),
            onScreensaver: screensaver)
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(requirePasswordAfterHours, forKey: SettingsKeys.requirePasswordAfterHours)
        defaults.set(idleMinutes, forKey: SettingsKeys.idleLockMinutes)
        defaults.set(backgroundMinutes, forKey: SettingsKeys.lockWhenBackgroundMinutes)
        defaults.set(onSleep, forKey: SettingsKeys.lockOnSleep)
        defaults.set(onScreenLock, forKey: SettingsKeys.lockOnScreenLock)
        defaults.set(onScreensaver, forKey: SettingsKeys.lockOnScreensaver)
    }
}

/// Ready-made sets of lock settings. 1Password doesn't publish all of its values,
/// so these are ours; Balanced is what a new install starts with.
public enum UnlockPreset: String, CaseIterable, Sendable {
    case convenient, balanced, strict

    public var settings: LockSettings {
        switch self {
        case .convenient:
            LockSettings(requirePasswordAfterHours: 0, idleMinutes: 60, backgroundMinutes: 0,
                         onSleep: true, onScreenLock: true, onScreensaver: false)
        case .balanced:
            LockSettings(requirePasswordAfterHours: 72, idleMinutes: 10, backgroundMinutes: 0,
                         onSleep: true, onScreenLock: true, onScreensaver: true)
        case .strict:
            LockSettings(requirePasswordAfterHours: 8, idleMinutes: 1, backgroundMinutes: 1,
                         onSleep: true, onScreenLock: true, onScreensaver: true)
        }
    }

    /// nil when the settings are the user's own mix.
    public static func matching(_ settings: LockSettings) -> UnlockPreset? {
        allCases.first { $0.settings == settings }
    }
}
