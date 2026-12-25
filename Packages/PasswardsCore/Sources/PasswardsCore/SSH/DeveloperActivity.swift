import Foundation

/// One use of the SSH agent or the command-line tool. Names items, never values.
public struct DeveloperActivity: Codable, Sendable, Identifiable, Equatable {
    public enum Tool: String, Codable, Sendable { case ssh, commandLine }

    public enum Outcome: String, Codable, Sendable {
        case approved
        /// Allowed by an approval given earlier.
        case remembered
        /// Allowed without asking, because no secret was involved.
        case allowed
        case denied
        case failed
    }

    public var id: UUID
    public var date: Date
    public var tool: Tool
    /// The app the request came from, such as "Terminal".
    public var app: String
    public var appBundleID: String?
    /// What it ran, such as "git › ssh" or "item get".
    public var command: String
    /// The key or item, if one was involved.
    public var subject: String?
    public var outcome: Outcome

    public init(id: UUID = UUID(), date: Date = Date(), tool: Tool, app: String, appBundleID: String? = nil,
                command: String, subject: String? = nil, outcome: Outcome) {
        self.id = id
        self.date = date
        self.tool = tool
        self.app = app
        self.appBundleID = appBundleID
        self.command = command
        self.subject = subject
        self.outcome = outcome
    }
}

/// Where activity is kept. An encrypted, stored log can replace `MemoryActivityLog`.
/// Every call may be made only while the vault is unlocked.
public protocol DeveloperActivityLog: Sendable {
    func append(_ activity: DeveloperActivity) async throws
    /// Newest first.
    func recent(limit: Int) async throws -> [DeveloperActivity]
    func removeAll() async throws
    /// The vault locked: drop anything readable from memory.
    func vaultDidLock() async
}

/// Keeps activity until the vault locks or the app quits.
public actor MemoryActivityLog: DeveloperActivityLog {
    static let capacity = 500
    private var entries: [DeveloperActivity] = []

    public init() {}

    public func append(_ activity: DeveloperActivity) {
        entries.insert(activity, at: 0)
        if entries.count > Self.capacity { entries.removeLast(entries.count - Self.capacity) }
    }

    public func recent(limit: Int) -> [DeveloperActivity] { Array(entries.prefix(limit)) }
    public func removeAll() { entries = [] }
    public func vaultDidLock() { entries = [] }
}
