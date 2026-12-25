import Foundation

/// Names one value in `UIStateStore` and its type. Declare a feature's own keys in an
/// extension: `static var myKey: UIStateKey<String> { .init("myKey") }`.
public struct UIStateKey<Value: Codable & Sendable>: Sendable {
    let name: String
    public init(_ name: String) { self.name = name }
}

/// The place to reopen after the next unlock.
public struct SavedPlace: Codable, Sendable, Equatable {
    /// The app's own name for the sidebar section, e.g. "tag".
    public var section: String
    /// What it shows: a tag, category, vault ID…
    public var value: String?
    public var itemID: String?

    public init(section: String, value: String? = nil, itemID: String? = nil) {
        self.section = section
        self.value = value
        self.itemID = itemID
    }
}

extension UIStateKey where Value == [String] {
    /// Newest first. Add with `UIStateStore.add(_:to:)`.
    public static var recentSearches: Self { .init("recentSearches") }
    /// Items opened from search, by ID, newest first.
    public static var recentItems: Self { .init("recentItems") }
}

extension UIStateKey where Value == SavedPlace {
    public static var lastPlace: Self { .init("lastPlace") }
}

/// Small pieces of UI state that reveal vault contents (searches, tag names), so they
/// don't belong in UserDefaults. This device only.
public struct UIStateStore: Sendable {
    let value: SealedValue<[String: Data]>

    public init(database: AppDatabase, keyStore: KeyStore) {
        value = SealedValue(database: database, keyStore: keyStore, name: "uiState", purpose: "uistate")
    }

    /// nil when never set, or stored in a shape this version can't read.
    public func get<T>(_ key: UIStateKey<T>) async throws -> T? {
        try await value.load()?[key.name].flatMap { try? JSONDecoder().decode([T].self, from: $0).first }
    }

    /// nil removes the value.
    public func set<T>(_ new: T?, for key: UIStateKey<T>) async throws {
        let data = try new.map { try JSONEncoder().encode([$0]) }
        try await value.update(from: [:]) { $1[key.name] = data }
    }

    /// Puts `entry` first in a list without repeating it (ignoring case), keeping the
    /// newest `limit`.
    public func add(_ entry: String, to key: UIStateKey<[String]>, limit: Int = 10) async throws {
        let entry = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.isEmpty else { return }
        try await value.update(from: [:]) { _, state in
            let old = state[key.name].flatMap { try? JSONDecoder().decode([[String]].self, from: $0).first } ?? []
            let list = [entry] + old.filter { $0.caseInsensitiveCompare(entry) != .orderedSame }
            state[key.name] = try JSONEncoder().encode([Array(list.prefix(limit))])
        }
    }

    public func clear() async throws { try await value.clear() }
}
