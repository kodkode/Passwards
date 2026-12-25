import Foundation
import GRDB

public struct ItemUsage: Codable, Sendable, Equatable {
    public var lastUsed: Date
    public var count: Int

    public init(lastUsed: Date, count: Int) {
        self.lastUsed = lastUsed
        self.count = count
    }
}

/// When and how often items were used (copied, filled, opened in the browser), for
/// sorting and suggestions. This device only.
public struct ItemUsageStore: Sendable {
    let value: SealedValue<[String: ItemUsage]>

    public init(database: AppDatabase, keyStore: KeyStore) {
        value = SealedValue(database: database, keyStore: keyStore, name: "itemUsage", purpose: "usage")
    }

    public func recordUse(itemID: String, at date: Date = Date()) async throws {
        try await value.update(from: [:]) { db, usage in
            let ids = try Set(String.fetchAll(db, sql: "SELECT id FROM item"))
            guard ids.contains(itemID) else { return }
            var entry = usage[itemID] ?? ItemUsage(lastUsed: date, count: 0)
            entry.lastUsed = max(entry.lastUsed, date)
            entry.count += 1
            usage[itemID] = entry
            usage = usage.filter { ids.contains($0.key) } // forget deleted items
        }
    }

    /// Usage by item ID.
    public func all() async throws -> [String: ItemUsage] { try await value.load() ?? [:] }
    public func clear() async throws { try await value.clear() }
}
