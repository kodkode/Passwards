import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Everything that can be done to one or more items. The list's context menu, the
/// Item menu and the item page's own menu all use this, so they offer the same
/// things and behave the same.
struct ItemActions {
    let store: VaultStore
    let items: [ItemSummary]

    private var ids: [String] { items.map(\.id) }
    /// The item, when there is only one.
    var single: ItemSummary? { items.count == 1 ? items.first : nil }

    // MARK: What applies

    var areDeleted: Bool { !items.isEmpty && items.allSatisfy { $0.trashedAt != nil } }
    /// In a list, so neither deleted nor nothing.
    var canChange: Bool { !items.isEmpty && !items.contains { $0.trashedAt != nil } }
    var canEdit: Bool { single != nil && canChange && store.editorPrevious?.id != single?.id }
    var areFavorites: Bool { items.allSatisfy(\.overview.isFavorite) }
    var areArchived: Bool { !items.isEmpty && items.allSatisfy(\.overview.isArchived) }
    var hasPassword: Bool { single?.overview.strengthBucket != nil }
    var hasOneTimePassword: Bool { single?.overview.hasOTP == true }
    var website: URL? { single?.overview.allWebsites.lazy.compactMap(WebAddress.url).first }
    var canOpenAndFill: Bool { canChange && single?.overview.category == .login && website != nil && hasPassword }

    // MARK: Doing it

    func edit() {
        guard canEdit, let id = single?.id else { return }
        Task { if let item = await store.item(id: id) { store.beginEditing(item) } }
    }

    var isRevealed: Bool { single.map { store.revealedItemIDs.contains($0.id) } ?? false }

    func toggleReveal() {
        guard let id = single?.id else { return }
        if store.revealedItemIDs.remove(id) == nil { store.revealedItemIDs.insert(id) }
    }

    func openInWindow() {
        guard let id = single?.id else { return }
        store.recordUse(id)
        AppWindows.shared.openWindow?(id: ItemWindow.sceneID, value: id)
    }

    func toggleFavorite() {
        let favorite = !areFavorites
        Task { await store.setFavorite(favorite, itemIDs: ids) }
    }

    func addTag(_ tag: String) { Task { await store.addTag(tag, itemIDs: ids) } }

    func move() {
        AppWindows.shared.showMain()
        store.leavingEditor(of: ids) { store.vaultPicker = VaultPickerRequest(purpose: .move, itemIDs: ids) }
    }

    /// Asks for the vault only when there is a choice.
    func duplicate() {
        if store.vaults.count > 1 {
            AppWindows.shared.showMain()
            store.vaultPicker = VaultPickerRequest(purpose: .duplicate, itemIDs: ids)
        } else {
            Task { await store.duplicate(itemIDs: ids, toVault: nil) }
        }
    }

    func toggleArchived() {
        let archive = !areArchived
        store.leavingEditor(of: ids) { Task { await store.setArchived(archive, itemIDs: ids) } }
    }

    func trash() {
        store.leavingEditor(of: ids) { Task { await store.trash(itemIDs: ids) } }
    }

    func restore() { Task { await store.restore(itemIDs: ids) } }

    /// Always asks first: this can't be undone.
    func deletePermanently() {
        AppWindows.shared.showMain()
        store.deleteConfirmation = items
    }

    /// ⌘⌫: to Recently Deleted, and from there for good (after asking).
    func delete() {
        if areDeleted { deletePermanently() } else if canChange { trash() }
    }

    // MARK: Copying

    var copyPrimaryTitle: String { single.map { $0.overview.category == .login } ?? true ? "Copy Username" : "Copy Main Field" }

    /// The username, or whatever the item is mostly about.
    func copyPrimary() {
        copy(missing: single?.overview.category == .login ? "This login has no username" : "There’s nothing to copy in this item",
             VaultQuery.primaryField)
    }

    func copyPassword() { copy(missing: "This item has no password") { $0.details.firstField(withPurpose: .password) } }
    func copyOneTimePassword() { copy(missing: "This item has no one-time password") { $0.details.firstField(ofKind: .otp) } }

    /// Fetches the details on demand; nothing is copied if the vault locks meanwhile.
    private func copy(missing: String, _ field: @escaping (VaultItem) -> ItemField?) {
        guard let id = single?.id else { return }
        Task {
            guard let item = await store.item(id: id) else { return }
            guard let field = field(item), !field.value.isEmpty else {
                return store.showToast(missing)
            }
            Self.copy(field, of: id, store: store)
        }
    }

    /// Copies one field, a one-time password as its current code.
    static func copy(_ field: ItemField, of itemID: String, store: VaultStore) {
        guard store.appState.phase == .unlocked else { return }
        if field.kind == .otp {
            // Never the setup key itself, which would be pasted as if it were a code.
            guard let generator = TOTPGenerator(userInput: field.value) else {
                return store.showToast("This one-time password isn’t set up correctly")
            }
            ClipboardManager.copy(generator.code(), concealed: true)
        } else {
            ClipboardManager.copy(field.value, concealed: field.isSecretWhenCopied)
        }
        store.recordUse(itemID)
        let label = field.label.isEmpty ? field.kind.displayName : field.label
        store.showToast(label.prefix(1).uppercased() + label.dropFirst() + " copied")
    }

    // MARK: Debugging

    func copyID() {
        guard let id = single?.id else { return }
        ClipboardManager.copy(id)
        store.showToast("Item ID copied")
    }

    /// Everything in the item, passwords included.
    func copyJSON() {
        guard let id = single?.id else { return }
        Task {
            guard let item = await store.item(id: id) else { return }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            guard let json = try? encoder.encode(item), store.appState.phase == .unlocked else { return }
            ClipboardManager.copy(String(decoding: json, as: UTF8.self), concealed: true)
            store.showToast("Item JSON copied")
        }
    }

    // MARK: Websites

    func openWebsite() {
        guard let id = single?.id, let website else { return }
        store.recordUse(id)
        Self.open(website, store: store)
    }

    static func open(_ url: URL, store: VaultStore) {
        // The test app must not open the user's browser.
        if TestMode.isOn { return store.showToast("Would open \(url.host() ?? url.absoluteString)") }
        NSWorkspace.shared.open(url)
    }

    func openAndFill() {
        guard canOpenAndFill, let id = single?.id, let website else { return }
        if TestMode.isOn { return store.showToast("Would open \(website.host() ?? "") and fill") }
        store.openAndFill(itemID: id, urlString: website.absoluteString)
    }
}

/// The actions as menu items, leaving out what doesn't apply. For context menus and
/// the item page's three-dot menu.
struct ItemActionsMenu: View {
    let actions: ItemActions
    /// Off unless turned on in Settings › Advanced.
    @AppStorage(SettingsKeys.showsDebugActions) private var showsDebugActions = false

    var body: some View {
        if actions.areDeleted {
            Button("Restore") { actions.restore() }
            Button("Delete Permanently…", role: .destructive) { actions.deletePermanently() }
        } else if actions.canChange {
            if let single = actions.single {
                Button("Open in New Window") { actions.openInWindow() }
                Button("Edit") { actions.edit() }.disabled(!actions.canEdit)
                Divider()
                if !single.overview.subtitle.isEmpty && single.overview.category == .login {
                    Button("Copy Username") { actions.copyPrimary() }
                }
                if actions.hasPassword { Button("Copy Password") { actions.copyPassword() } }
                if actions.hasOneTimePassword { Button("Copy One-Time Password") { actions.copyOneTimePassword() } }
                if actions.website != nil {
                    Button("Open in Browser") { actions.openWebsite() }
                    if actions.canOpenAndFill { Button("Open and Fill") { actions.openAndFill() } }
                }
                if actions.hasPassword || actions.hasOneTimePassword || actions.website != nil { Divider() }
            }
            Button(actions.areFavorites ? "Remove from Favorites" : "Add to Favorites") { actions.toggleFavorite() }
            let tags = actions.store.allTags
            if !tags.isEmpty {
                Menu("Add Tag") {
                    ForEach(tags, id: \.self) { tag in Button(tag) { actions.addTag(tag) } }
                }
            }
            Button("Move…") { actions.move() }
            Button(actions.store.vaults.count > 1 ? "Duplicate…" : "Duplicate") { actions.duplicate() }
            Divider()
            Button(actions.areArchived ? "Unarchive" : "Archive") { actions.toggleArchived() }
            Button("Delete", role: .destructive) { actions.trash() }
        }
        if showsDebugActions, actions.single != nil {
            Divider()
            Button("Copy Item JSON") { actions.copyJSON() }
            Button("Copy Item ID") { actions.copyID() }
        }
    }
}

extension View {
    /// ⌘C copies the main field and Delete archives. As commands of a view rather than
    /// menu shortcuts, so text fields and selected text get these keys first.
    func itemKeyCommands(_ store: VaultStore, isOn: Bool = true) -> some View {
        var actions: ItemActions { ItemActions(store: store, items: store.commandItems) }
        return onCommand(#selector(NSText.copy(_:)), perform: isOn ? { actions.copyPrimary() } : nil)
            .onDeleteCommand(perform: isOn ? { if actions.canChange, !actions.areArchived { actions.toggleArchived() } } : nil)
    }
}
