import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The last passwords taken from the generator, newest first. Kept encrypted on
/// this Mac by `GeneratorHistoryStore`; in memory only while unlocked.
@Observable
final class GeneratorHistory {
    static let shared = GeneratorHistory()

    private(set) var entries: [GeneratedPassword] = []
    /// `entries` holds what was saved, so it may be added to and saved again.
    private var isLoaded = false
    private weak var core: AccountController?

    func attach(_ core: AccountController) { self.core = core }

    private var store: GeneratorHistoryStore? {
        guard let core, core.phase == .unlocked, let database = core.database else { return nil }
        return GeneratorHistoryStore(database: database, keyStore: core.keyStore)
    }

    func load() async {
        guard !isLoaded, let core, let store,
              let saved = try? await core.whileUnlocked({ try await store.load() }), !isLoaded else { return }
        entries = saved
        isLoaded = true
    }

    func add(_ value: String) {
        Task {
            await load()
            // Checked after the wait: nothing may come back after a lock.
            guard isLoaded, let store else { return }
            entries = GeneratorHistoryStore.adding(value, to: entries)
            try? await store.save(entries)
        }
    }

    func erase() {
        entries = []
        let store = store
        Task {
            do { try await store?.clear() } catch {
                isLoaded = false
                await load() // still there, so show it
            }
        }
    }

    /// On lock. The encrypted copy stays.
    func clear() {
        entries = []
        isLoaded = false
    }
}
