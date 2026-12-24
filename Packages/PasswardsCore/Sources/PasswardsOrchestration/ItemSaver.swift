import Foundation
import PasswardsCore

public enum ItemSaveError: Error {
    /// The vault isn't open (locked mid-save).
    case locked
    /// No vault to put the item in yet, e.g. right after signing in on a new device.
    case noVault
}

/// The one path both apps use to write an edited item. Throws on every failure so
/// an editor can stay open instead of closing over a save that never happened.
public struct ItemSaver: Sendable {
    let items: ItemRepository
    let vaults: VaultRepository

    public init(items: ItemRepository, vaults: VaultRepository) {
        self.items = items
        self.vaults = vaults
    }

    /// Creates `item`, or updates it if an earlier attempt already inserted it.
    @discardableResult
    public func create(_ item: VaultItem) async throws -> VaultItem {
        var item = item
        VaultQuery.reconcileOverview(&item)
        if try await vaults.vaultRecord(id: item.vaultID) == nil {
            guard let first = try await vaults.allVaults().first else { throw ItemSaveError.noVault }
            item.vaultID = first.id
        }
        if try await items.item(id: item.id) != nil {
            try await items.update(item)
        } else {
            try await items.create(item)
        }
        return item
    }

    /// Saves an edit that started from `base`, merged over whatever is stored now.
    /// A replaced primary password goes to the item's password history. If the item
    /// was deleted meanwhile, the edit is kept as a new item.
    @discardableResult
    public func save(_ edited: VaultItem, base: VaultItem) async throws -> VaultItem {
        guard let current = try await items.item(id: edited.id) else {
            return try await create(Self.copy(of: edited))
        }
        var item = ItemMerge.merge(edited: edited, base: base, current: current)
        if let old = current.details.firstField(withPurpose: .password)?.value, !old.isEmpty,
           old != item.details.firstField(withPurpose: .password)?.value {
            item.details.passwordHistory.append(PasswordHistoryEntry(value: old, replacedAt: Date()))
            item.details.passwordHistory = Array(item.details.passwordHistory.suffix(50))
        }
        VaultQuery.reconcileOverview(&item)
        try await items.update(item)
        return item
    }

    /// A new item with the same contents. File references are dropped: attachments
    /// are stored per originating item.
    public static func copy(of item: VaultItem) -> VaultItem {
        var details = item.details
        for s in details.sections.indices {
            for f in details.sections[s].fields.indices where details.sections[s].fields[f].kind == .file {
                details.sections[s].fields[f].value = ""
            }
        }
        return VaultItem(vaultID: item.vaultID, overview: item.overview, details: details)
    }

    /// What to tell the user when a save throws.
    public static func message(for error: Error) -> String {
        switch error {
        case ItemSaveError.noVault:
            "Your vault hasn’t finished downloading from iCloud yet. Your changes are still here. Try again in a moment."
        case AttachmentStore.AttachmentError.fileTooLarge:
            "Attachments are limited to 25 MB. Choose a smaller file and save again."
        case let error as CocoaError:
            "\(error.localizedDescription) Your changes are still here."
        default:
            "Something went wrong while saving. Your changes are still here. Try again."
        }
    }
}
