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
    /// `files` go in with it, keyed by the ID of the `.file` field each belongs to.
    @discardableResult
    public func create(_ item: VaultItem, files: [UUID: ItemRepository.NewFile] = [:]) async throws -> VaultItem {
        var item = item
        Self.settle(&item)
        if try await vaults.vaultRecord(id: item.vaultID) == nil {
            guard let first = try await vaults.allVaults().first else { throw ItemSaveError.noVault }
            item.vaultID = first.id
        }
        if let stored = try await items.item(id: item.id) {
            // Its files went in with it the first time.
            let storedFields = stored.details.sections.flatMap(\.fields)
            for s in item.details.sections.indices {
                for f in item.details.sections[s].fields.indices {
                    let id = item.details.sections[s].fields[f].id
                    guard files[id] != nil, let field = storedFields.first(where: { $0.id == id }) else { continue }
                    item.details.sections[s].fields[f].value = field.value
                }
            }
            try await items.update(item)
        } else {
            return try await items.create(item, files: files)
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
        item.details.keepPasswordHistory(of: current.details)
        Self.settle(&item)
        try await items.update(item)
        return item
    }

    /// A Password that gains a username is a Login, and an item without a title is
    /// named after its category. Then the derived overview bits.
    private static func settle(_ item: inout VaultItem) {
        if item.overview.category == .password,
           item.details.firstField(withPurpose: .username)?.value.isEmpty == false {
            item.overview.category = .login
        }
        if item.overview.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            item.overview.title = item.overview.category.displayName
        }
        VaultQuery.reconcileOverview(&item)
        item.applyAutofillRules()
    }

    /// A new item with the same contents. File references are dropped: attachments
    /// are stored per originating item. To copy an item with its files, use
    /// `ItemRepository.duplicate`.
    public static func copy(of item: VaultItem) -> VaultItem {
        var details = item.details
        for s in details.sections.indices {
            for f in details.sections[s].fields.indices where details.sections[s].fields[f].kind == .file {
                details.sections[s].fields[f].value = ""
            }
        }
        var overview = item.overview
        overview.iconAttachmentID = nil
        return VaultItem(vaultID: item.vaultID, overview: overview, details: details)
    }

    /// What to tell the user when a save throws.
    public static func message(for error: Error) -> String {
        switch error {
        case ItemSaveError.noVault:
            "Your vault hasn’t finished downloading from iCloud yet. Your changes are still here. Try again in a moment."
        case AttachmentStore.AttachmentError.fileTooLarge:
            "Attachments are limited to 25 MB. Choose a smaller file and save again."
        case AttachmentStore.AttachmentError.notAnImage:
            "That file isn’t a picture that can be used as an icon. Choose another one."
        case AttachmentStore.AttachmentError.notFound:
            "One of this item’s files isn’t on this device yet. Try again when syncing has finished."
        case let error as CocoaError:
            "\(error.localizedDescription) Your changes are still here."
        default:
            "Something went wrong while saving. Your changes are still here. Try again."
        }
    }
}
