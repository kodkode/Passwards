import Foundation

/// A password taken from the generator (copied or filled into an item).
public struct GeneratedPassword: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var value: String
    public var date: Date

    public init(id: UUID = UUID(), value: String, date: Date = Date()) {
        self.id = id
        self.value = value
        self.date = date
    }
}

/// Keeps the last generated passwords on disk, for when a website didn't accept one
/// or an item was closed without saving.
public struct GeneratorHistoryStore: Sendable {
    public static let limit = 20
    static let key = "generatorHistory"
    private let sealed: SealedValue<[GeneratedPassword]>

    public init(database: AppDatabase, keyStore: KeyStore) {
        sealed = SealedValue(database: database, keyStore: keyStore, name: Self.key, purpose: "generator")
    }

    /// `list` with `value` first, without repeats, cut to the limit.
    public static func adding(_ value: String, to list: [GeneratedPassword], date: Date = Date()) -> [GeneratedPassword] {
        Array(([GeneratedPassword(value: value, date: date)] + list.filter { $0.value != value }).prefix(limit))
    }

    public func save(_ list: [GeneratedPassword]) async throws { try await sealed.save(list) }
    public func load() async throws -> [GeneratedPassword] { try await sealed.load() ?? [] }
    public func clear() async throws { try await sealed.clear() }
}
