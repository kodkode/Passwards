import SwiftUI
import PasswardsCore
import PasswardsOrchestration

extension VaultStore {
    /// Creates a vault, or changes `id`. An empty description removes it, nil keeps it.
    @discardableResult
    func saveVault(id: String?, _ attributes: VaultAttributes) async -> Bool {
        var created: Vault?
        let done = await perform(id == nil ? "create the vault" : "save the vault") {
            if let id {
                try await openVaults().updateVaultAttributes(attributes, vaultID: id)
            } else {
                created = try await openVaults().createVault(attributes: attributes)
            }
        }
        // It would seem to be missing if the collection doesn't have it.
        if done, let created, scopeVaultIDs?.contains(created.id) == false {
            leavingEditor { [self] in
                useCollection(nil)
                apply(Place(filter: .vault(created.id)))
            }
        }
        return done
    }

    /// The first vault came with the account and always stays, so there is one left
    /// to put items in.
    func canDelete(_ vault: Vault) -> Bool { vaults.count > 1 && vault.id != vaults.first?.id }

    /// Everything in a vault, archived and deleted items included.
    func itemCount(inVault id: String) -> Int { summaries.lazy.filter { $0.vaultID == id }.count }

    /// Opens the confirmation, after the question about an edit open in that vault.
    func requestDelete(_ vault: Vault) {
        if editorItem?.vaultID == vault.id {
            leavingEditor { [self] in vaultSheet = .delete(vault) }
        } else {
            vaultSheet = .delete(vault)
        }
    }

    /// Deletes a vault and everything in it for good, then opens the next one.
    func deleteVault(_ vault: Vault) async -> Bool {
        // By ID: sync may have changed the vault since the confirmation opened.
        guard canDelete(vault), let index = scopedVaults.firstIndex(where: { $0.id == vault.id }) else { return false }
        let wasOpen = filter == .vault(vault.id)
        let done = await perform({ error in
            if case VaultRepositoryError.lastVault = error { "You need at least one vault." } else { "Couldn’t delete the vault. Try again." }
        }) {
            try await openVaults().deleteVault(id: vault.id)
        }
        guard done else { return false }
        let left = scopedVaults
        if wasOpen, !left.isEmpty { apply(Place(filter: .vault(left[min(index, left.count - 1)].id))) }
        showToast("\(vault.attributes.name) deleted")
        return true
    }
}
