import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Opens the collections dialog, on one of them or on a new one.
struct CollectionsRequest: Identifiable {
    let id = UUID()
    var collectionID: String?
}

/// Collections: named sets of vaults that limit what the window (and Quick Access)
/// shows. They stay on this Mac.
extension VaultStore {
    var activeCollection: VaultCollection? { collections.first { $0.id == activeCollectionID } }

    /// Without them (they can't be read) the window shows every vault.
    func loadCollections() async -> [VaultCollection] {
        (try? await appState.core.collections?.all()) ?? []
    }

    func vaults(in collection: VaultCollection) -> [Vault] {
        vaults.filter { collection.contains(vaultID: $0.id) }
    }

    /// Chosen by the user: stays on the current list if the collection has it.
    func showCollection(_ id: String?) {
        accountMenuShown = false
        guard id != activeCollectionID else { return }
        leavingEditor { [self] in
            useCollection(id)
            let list = exists(filter) ? filter : .allItems
            let item = selectedItemID.flatMap(summary).flatMap { isInScope($0) ? $0.id : nil }
            apply(Place(filter: list, itemID: item, check: watchtower.focus))
        }
    }

    /// 0 is every vault, then the collections in their order (⌘1 to ⌘9).
    func selectScope(index: Int) {
        if index == 0 { showCollection(nil) } else if collections.indices.contains(index - 1) { showCollection(collections[index - 1].id) }
    }

    /// Only changes the collection. Whoever calls this then goes to a list in it.
    func useCollection(_ id: String?) {
        activeCollectionID = collections.contains { $0.id == id } ? id : nil
        guard placeRestored else { return }
        let active = activeCollectionID
        savedState.save("collection", in: appState.core.uiState) { try await $0.set(active, for: .activeCollection) }
    }

    /// `shownVaultIDs`: the vaults the user could choose from.
    func saveCollection(_ collection: VaultCollection, shownVaultIDs: Set<String>) async -> Bool {
        await writeCollections("save the collection") { try await $0.save(collection, shownVaultIDs: shownVaultIDs) }
    }

    func deleteCollection(id: String) async -> Bool {
        await writeCollections("delete the collection") { try await $0.delete(id: id) }
    }

    /// Nothing of this syncs, and no item changes, so there is no need to load everything again.
    private func writeCollections(_ action: String, _ write: (CollectionStore) async throws -> Void) async -> Bool {
        do {
            guard let store = appState.core.collections else { return false }
            try await write(store)
            guard let new = try await appState.core.whileUnlocked({ try await store.all() }) else { return false }
            collections = new
            if activeCollectionID != nil, activeCollection == nil { useCollection(nil) }
            leaveMissingList()
            deselectMissing()
            return true
        } catch {
            if appState.phase == .unlocked { errorMessage = "Couldn’t \(action). Try again." }
            return false
        }
    }
}
