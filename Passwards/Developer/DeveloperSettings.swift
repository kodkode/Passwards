import Foundation
import PasswardsCore
import PasswardsOrchestration

extension SettingsKeys {
    static let sshApprovalScope = "sshApprovalScope"
    static let sshApprovalDuration = "sshApprovalDuration"
    static let developerActivityEnabled = "developerActivityEnabled"
}

/// The developer switches. Every screen reads this one object, so a change in one
/// place shows everywhere at once.
@Observable
final class DeveloperSettings {
    static let shared = DeveloperSettings()

    /// Change through `SSHAgentController.setEnabled`, which also starts or stops it.
    var sshAgentEnabled: Bool { didSet { defaults.set(sshAgentEnabled, forKey: SettingsKeys.sshAgentEnabled) } }
    /// Change through `CLIControlController.setEnabled`.
    var commandLineEnabled: Bool { didSet { defaults.set(commandLineEnabled, forKey: SettingsKeys.cliAccessEnabled) } }
    /// Preselected in the approval prompt.
    var approvalScope: SSHApprovalScope { didSet { defaults.set(approvalScope.rawValue, forKey: SettingsKeys.sshApprovalScope) } }
    var approvalDuration: ApprovalDuration { didSet { defaults.set(approvalDuration.rawValue, forKey: SettingsKeys.sshApprovalDuration) } }
    var recordsActivity: Bool { didSet { defaults.set(recordsActivity, forKey: SettingsKeys.developerActivityEnabled) } }

    private let defaults = UserDefaults.standard

    private init() {
        sshAgentEnabled = defaults.bool(forKey: SettingsKeys.sshAgentEnabled)
        commandLineEnabled = defaults.bool(forKey: SettingsKeys.cliAccessEnabled)
        recordsActivity = defaults.object(forKey: SettingsKeys.developerActivityEnabled) as? Bool ?? true

        // Before scopes there were two settings: whether to ask, and for how many
        // seconds an answer counted for every app. "Never ask" becomes the widest
        // scope, which asks once per key after each unlock.
        let oldSeconds = defaults.integer(forKey: SettingsKeys.sshApprovalCacheSeconds)
        let neverAsked = defaults.object(forKey: SettingsKeys.sshApprovalRequired) as? Bool == false
        approvalScope = defaults.string(forKey: SettingsKeys.sshApprovalScope).flatMap(SSHApprovalScope.init)
            ?? (neverAsked || oldSeconds > 0 ? .allApps : .everyRequest)
        approvalDuration = (defaults.object(forKey: SettingsKeys.sshApprovalDuration) as? Int).flatMap(ApprovalDuration.init)
            ?? (neverAsked ? nil : ApprovalDuration(rawValue: oldSeconds)) ?? .untilLock
    }
}

/// How long a remembered approval lasts, in seconds. Locking always ends it.
enum ApprovalDuration: Int, CaseIterable, Identifiable {
    case oneMinute = 60
    case fiveMinutes = 300
    case oneHour = 3600
    case eightHours = 28800
    case oneDay = 86400
    case untilLock = 0

    var id: Int { rawValue }
    var seconds: TimeInterval? { self == .untilLock ? nil : TimeInterval(rawValue) }

    var title: String {
        switch self {
        case .oneMinute: "1 minute"
        case .fiveMinutes: "5 minutes"
        case .oneHour: "1 hour"
        case .eightHours: "8 hours"
        case .oneDay: "24 hours"
        case .untilLock: "Until Passwards locks"
        }
    }
}

extension SSHApprovalScope {
    var title: String {
        switch self {
        case .everyRequest: "Every time"
        case .session: "Once per terminal window"
        case .app: "Once per app"
        case .allApps: "Once for all apps"
        }
    }
}

/// Whether a local service is up.
enum ServiceStatus: Equatable {
    case off
    case running
    case failed(String)
}

/// Runs `action` after every lock, for as long as `owner` exists.
func onEveryLock<Owner: AnyObject & Sendable>(of core: AccountController, _ owner: Owner, _ action: @escaping @MainActor (Owner) -> Void) {
    withObservationTracking {
        _ = core.lockCount
    } onChange: { [weak core, weak owner] in
        Task { @MainActor in
            guard let core, let owner else { return }
            onEveryLock(of: core, owner, action)
            action(owner)
        }
    }
}
