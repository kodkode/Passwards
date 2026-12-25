import Foundation
import PasswardsCore
import PasswardsOrchestration

/// What the Activity pages show. Names items, so it is dropped on every lock; a
/// stored `log` brings it back with `load()` after the next unlock.
@Observable
final class DeveloperActivityStore {
    static let shared = DeveloperActivityStore()
    static let limit = 500

    private(set) var entries: [DeveloperActivity] = []

    /// Assign an encrypted, stored log here once there is one.
    @ObservationIgnored var log: any DeveloperActivityLog = MemoryActivityLog()
    /// Runs the log's work in order.
    @ObservationIgnored private var pending: Task<Void, Never>?

    /// Only call while the vault is unlocked.
    func record(_ activity: DeveloperActivity) {
        guard DeveloperSettings.shared.recordsActivity else { return }
        entries = Array(([activity] + entries).prefix(Self.limit))
        enqueue { try? await $0.append(activity) }
    }

    func load(_ core: AccountController) async {
        while true {
            let written = pending
            await written?.value
            guard let stored = await core.whileUnlocked({ try? await log.recent(limit: Self.limit) }), let stored else { return }
            guard pending == written else { continue } // something was added or cleared meanwhile
            entries = stored
            return
        }
    }

    func clear() {
        entries = []
        enqueue { try? await $0.removeAll() }
    }

    func vaultDidLock() {
        entries = []
        enqueue { await $0.vaultDidLock() }
    }

    private func enqueue(_ work: @escaping (any DeveloperActivityLog) async -> Void) {
        pending = Task { [pending, log] in
            await pending?.value
            await work(log)
        }
    }
}
