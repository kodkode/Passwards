import PasswardsCore
import PasswardsOrchestration

extension UIStateKey where Value == [String] {
    static var foldedTags: Self { .init("foldedTags") }
}

extension UIStateKey where Value == [String: String] {
    static var profile: Self { .init("profile") }
}

extension UIStateKey where Value == String {
    static var activeCollection: Self { .init("activeCollection") }
}

/// How the window looked at the last lock. Tag names, searches and which items were
/// used are vault contents, so all of it is stored sealed, on this Mac only.
struct SavedState {
    var place: SavedPlace?
    var collectionID: String?
    var foldedTags: [String]
    var recentItems: [String]
    var recentSearches: [String]
    var usage: [String: ItemUsage]
    var profile: [String: String]

    /// Whatever can't be read is simply not restored.
    init(_ core: AccountController) async {
        let state = core.uiState
        func get<T>(_ key: UIStateKey<T>) async -> T? { (try? await state?.get(key)) ?? nil }
        place = await get(.lastPlace)
        collectionID = await get(.activeCollection)
        foldedTags = await get(.foldedTags) ?? []
        recentItems = await get(.recentItems) ?? []
        recentSearches = await get(.recentSearches) ?? []
        profile = await get(.profile) ?? [:]
        usage = (try? await core.itemUsage?.all()) ?? [:]
    }
}

/// Saves state one write at a time, and only the newest of several waiting values.
final class SavedStateWriter {
    typealias Write = (UIStateStore) async throws -> Void
    private var waiting: [String: Write] = [:]
    private var isWriting = false

    /// `name` tells which earlier value this one replaces.
    func save(_ name: String, in store: UIStateStore?, _ write: @escaping Write) {
        guard let store else { return }
        waiting[name] = write
        guard !isWriting else { return }
        isWriting = true
        Task {
            while let (name, write) = waiting.first {
                waiting[name] = nil
                try? await write(store) // it only makes the next start a little different
            }
            isWriting = false
        }
    }

    func clear() { waiting = [:] }
}
