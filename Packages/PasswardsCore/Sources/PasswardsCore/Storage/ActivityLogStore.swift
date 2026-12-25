import Foundation

/// What other programs asked for through the SSH agent and the command line. This
/// device only. Requests that arrive while locked can't be recorded (`record` throws):
/// the key that seals the log isn't in memory then.
public struct ActivityLogStore: Sendable {
    public static let capacity = 500
    let value: SealedValue<[DeveloperActivity]>

    public init(database: AppDatabase, keyStore: KeyStore) {
        value = SealedValue(database: database, keyStore: keyStore, name: "activityLog", purpose: "activity")
    }

    public func record(_ entry: DeveloperActivity) async throws {
        try await value.update(from: []) { _, entries in
            entries = Array(([entry] + entries).prefix(Self.capacity))
        }
    }

    /// Newest first.
    public func entries() async throws -> [DeveloperActivity] { try await value.load() ?? [] }
    public func clear() async throws { try await value.clear() }
}

extension ActivityLogStore: DeveloperActivityLog {
    public func append(_ activity: DeveloperActivity) async throws { try await record(activity) }
    public func recent(limit: Int) async throws -> [DeveloperActivity] { Array(try await entries().prefix(limit)) }
    public func removeAll() async throws { try await clear() }
    public func vaultDidLock() async {} // keeps nothing in memory
}
