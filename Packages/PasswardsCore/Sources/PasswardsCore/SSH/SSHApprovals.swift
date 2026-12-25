import Foundation

/// Who a remembered approval covers.
public enum SSHApprovalScope: String, Codable, Sendable, CaseIterable {
    case everyRequest
    /// The asking app, in the same terminal window or tab only.
    case session
    case app
    case allApps
}

/// The app and terminal session a request came from.
public struct SSHClientIdentity: Sendable, Equatable {
    /// One run of one app: quitting the app ends its approvals.
    public let app: String
    public let session: String

    public init(app: String, session: String) {
        self.app = app
        self.session = session
    }
}

/// Approvals the user chose to remember. Kept in memory only. Each covers one key
/// and counts from the moment it was given, not from its last use.
public struct SSHApprovals: Sendable {
    private struct Entry: Sendable {
        let keyBlob: Data
        let scope: SSHApprovalScope
        let client: SSHClientIdentity?
        let expires: Date?
        let lockCount: Int
    }

    private var entries: [Entry] = []

    public init() {}

    /// `lockCount` counts the vault's locks, so an approval can't outlive one even
    /// if nobody calls `clear`.
    public mutating func remember(keyBlob: Data, scope: SSHApprovalScope, client: SSHClientIdentity?,
                                  duration: TimeInterval?, now: Date = Date(), lockCount: Int) {
        entries.removeAll { $0.lockCount != lockCount || ($0.expires ?? .distantFuture) <= now }
        // Without knowing who asked, only "any app" means anything.
        guard scope == .allApps || (scope != .everyRequest && client != nil) else { return }
        entries.append(Entry(keyBlob: keyBlob, scope: scope, client: client,
                             expires: duration.map(now.addingTimeInterval), lockCount: lockCount))
    }

    public func covers(keyBlob: Data, client: SSHClientIdentity?, now: Date = Date(), lockCount: Int) -> Bool {
        entries.contains { entry in
            guard entry.keyBlob == keyBlob, entry.lockCount == lockCount,
                  now < entry.expires ?? .distantFuture else { return false }
            return switch entry.scope {
            case .everyRequest: false
            case .session: client != nil && entry.client == client
            case .app: client != nil && entry.client?.app == client?.app
            case .allApps: true
            }
        }
    }

    public mutating func clear() { entries = [] }
}
