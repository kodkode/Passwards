import SwiftUI
import PasswardsCore
import PasswardsOrchestration
import os

enum SidebarFilter: Hashable {
    case allItems
    case favorites
    case watchtower
    case category(PasswardsCore.Category)
    case tag(String)
    case vault(String)
    case archive
    case trash
}

enum SortKey: String, CaseIterable, Identifiable {
    case title = "Title"
    case dateEdited = "Date Edited"
    case dateCreated = "Date Created"
    var id: String { rawValue }
}

/// Unlock-time cache of decrypted overviews plus all item mutations.
/// Every mutation goes through the repository (encrypting) and then refreshes
/// the in-memory summaries.
@Observable
final class VaultStore {
    private(set) var vaults: [Vault] = []
    private(set) var summaries: [ItemSummary] = []

    var sidebarSelection: SidebarFilter = .allItems
    var selectedItemID: String?
    var searchText = ""
    var categoryFilter: PasswardsCore.Category?
    var sortKey: SortKey = .dateEdited   // 1P8 default: newest first, month groups
    var sortAscending = true

    /// When set, the detail pane shows the editor. `editorPrevious` is the
    /// pre-edit snapshot (nil = creating a new item) that a save is merged against.
    /// Change them only through `beginEditing` / `beginNewItem` / `endEditing`, so
    /// the two can't get out of step.
    private(set) var editorDraft: VaultItem?
    private(set) var editorPrevious: VaultItem?
    /// The open editor holds a draft recovered after a lock or quit.
    private(set) var editorResumed = false
    private var editorContentChanged = false

    /// A failed write, shown as an alert by the main window.
    var errorMessage: String?

    /// Files picked in the editor for `.file` fields, keyed by field ID.
    /// Encrypted and attached when the item is saved (the item row must exist
    /// before attachments can reference it).
    var pendingAttachments: [UUID: URL] = [:]

    var attachments: AttachmentStore? { appState.attachmentStore }

    private let appState: AppState
    let watchtower: WatchtowerState

    init(appState: AppState) {
        self.appState = appState
        self.watchtower = WatchtowerState(appState: appState)
    }

    private var items: ItemRepository? { appState.itemRepository }
    private var vaultRepo: VaultRepository? { appState.vaultRepository }

    func load() async {
        // Decryption requires the unlocked key store. Sync delivers remote
        // changes (onRemoteChanges → reloadFromRemote → load) that can arrive
        // while the vault is locked — decrypting then fails, and a locked vault
        // simply has nothing to load.
        guard appState.phase == .unlocked else { return }
        do {
            guard let loaded = try await appState.core.whileUnlocked({
                (try await vaultRepo?.allVaults() ?? [], try await items?.allSummaries() ?? [])
            }) else { return }
            (vaults, summaries) = loaded
        } catch {
            // A lock/unlock race or a single undecryptable record (e.g. a
            // foreign/corrupt CloudKit record) must never crash a password
            // manager. Log and keep whatever state we already had.
            Logger(subsystem: "com.michael.passwards", category: "vault-store")
                .error("VaultStore.load failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Editor session

    var editorHasChanges: Bool {
        editorDraft != nil && (editorContentChanged || editorResumed || !pendingAttachments.isEmpty)
    }

    func beginEditing(_ item: VaultItem) {
        openEditor(item, previous: item)
    }

    func beginNewItem(category: PasswardsCore.Category) {
        openEditor(newItem(category: category), previous: nil)
    }

    private func openEditor(_ draft: VaultItem, previous: VaultItem?, resumed: Bool = false) {
        editorPrevious = previous
        editorDraft = draft
        editorResumed = resumed
        editorContentChanged = false
        pendingAttachments = [:]
    }

    /// Called by the editor on every change; keeps the encrypted draft current.
    func editorChanged(_ item: VaultItem, isModified: Bool) {
        guard editorDraft?.id == item.id else { return }
        editorContentChanged = isModified
        if isModified || editorResumed {
            appState.core.editorDrafts.update(item, base: editorPrevious)
        } else {
            Task { await appState.core.editorDrafts.clear() } // typed, then undone
        }
    }

    /// Closes the editor for good (saved or discarded) and deletes its draft.
    func endEditing() async {
        editorDraft = nil
        editorPrevious = nil
        editorResumed = false
        editorContentChanged = false
        pendingAttachments = [:]
        await appState.core.editorDrafts.clear()
    }

    /// Reopens the edit that a lock or quit interrupted.
    func resumeDraft() async {
        guard editorDraft == nil, let draft = await appState.core.editorDrafts.load(),
              editorDraft == nil, appState.phase == .unlocked else { return }
        openEditor(draft.item, previous: draft.base, resumed: true)
    }

    func refresh() async {
        await load()
        appState.sync.kick()
    }

    /// Drops every piece of decrypted/sensitive state so locking the vault
    /// actually sheds secrets from memory. Called from `AppState.lock()`; the
    /// next unlock re-runs `load()`. Without this the shared store keeps
    /// decrypted overviews (titles, usernames, URLs) — and, if locked mid-edit,
    /// a full plaintext item including its password — resident after lock.
    func clearSecrets() {
        vaults = []
        summaries = []
        editorDraft = nil
        editorPrevious = nil
        editorResumed = false
        editorContentChanged = false
        errorMessage = nil
        pendingAttachments = [:]
        selectedItemID = nil
        searchText = ""
        categoryFilter = nil
        sidebarSelection = .allItems
        watchtower.clear()
    }

    /// Reload from disk without pushing (used when remote changes arrive).
    func reloadFromRemote() async {
        await load()
    }

    // MARK: Derived collections

    var allTags: [String] {
        Array(Set(summaries.filter { $0.trashedAt == nil && !$0.overview.isArchived }.flatMap(\.overview.tags))).sorted()
    }

    var trashCount: Int { summaries.lazy.filter { $0.trashedAt != nil }.count }

    func vaultName(_ id: String) -> String {
        vaults.first(where: { $0.id == id })?.attributes.name ?? "Vault"
    }

    /// The active sidebar selection mapped to the shared, navigation-free
    /// `VaultFilter`. The Watchtower case is resolved to its flagged item IDs here
    /// (that's the only macOS-specific part) so `VaultQuery` stays Watchtower-free.
    private var currentFilter: VaultFilter {
        switch sidebarSelection {
        case .allItems: return .allItems
        case .favorites: return .favorites
        case .watchtower:
            let flagged: Set<String>
            if let focus = watchtower.focus {
                flagged = watchtower.report.items(for: focus)
            } else {
                flagged = WatchtowerCheck.allCases.reduce(into: Set<String>()) {
                    $0.formUnion(watchtower.report.items(for: $1))
                }
            }
            return .flagged(flagged)
        case .category(let c): return .category(c)
        case .tag(let t): return .tag(t)
        case .vault(let id): return .vault(id)
        case .archive: return .archive
        case .trash: return .trash
        }
    }

    private var currentSortKey: VaultSortKey {
        switch sortKey {
        case .title: return .title
        case .dateEdited: return .dateEdited
        case .dateCreated: return .dateCreated
        }
    }

    /// Items shown for the current sidebar selection + search + filter + sort.
    var visibleSummaries: [ItemSummary] {
        VaultQuery.filteredSorted(
            summaries, filter: currentFilter, search: searchText,
            categoryFilter: categoryFilter, sortKey: currentSortKey, ascending: sortAscending
        )
    }

    /// List sections: grouped by month for date sorts (like 1P8), flat for title sort.
    var groupedSummaries: [(header: String?, items: [ItemSummary])] {
        VaultQuery.grouped(visibleSummaries, sortKey: currentSortKey)
    }

    var listTitle: String {
        switch sidebarSelection {
        case .allItems: "All Items"
        case .favorites: "Favorites"
        case .watchtower: "Watchtower"
        case .category(let c): c.displayName
        case .tag(let t): t
        case .vault(let id): vaultName(id)
        case .archive: "Archive"
        case .trash: "Recently Deleted"
        }
    }

    // MARK: Item CRUD

    /// Computes the derived overview bits (subtitle, strength, OTP flag) that
    /// keep list and Watchtower fast without decrypting details. Delegates to the
    /// shared, unit-tested `VaultQuery` so macOS and iOS derive identical overviews.
    static func reconcileOverview(_ item: inout VaultItem) {
        VaultQuery.reconcileOverview(&item)
    }

    func newItem(category: PasswardsCore.Category, vaultID: String? = nil) -> VaultItem {
        let targetVault = vaultID
            ?? { if case .vault(let id) = sidebarSelection { return id } else { return nil } }()
            ?? vaults.first?.id
            ?? ""
        var item = VaultItem(vaultID: targetVault)
        item.overview.category = category
        item.details = ItemDetails(sections: CategoryTemplates.template(for: category))
        if case .tag(let tag) = sidebarSelection {
            item.overview.tags = [tag]
        }
        return item
    }

    /// Runs a write and reports a failure instead of swallowing it. Returns whether
    /// it succeeded, so callers don't act as if a failed write had happened.
    @discardableResult
    private func perform(_ message: (Error) -> String, _ write: () async throws -> Void) async -> Bool {
        do {
            try await write()
            await refresh()
            return true
        } catch {
            Logger(subsystem: "com.michael.passwards", category: "vault-store")
                .error("write failed: \(String(describing: error), privacy: .public)")
            // Locking mid-write is expected; the draft is kept for the next unlock.
            if appState.phase == .unlocked { errorMessage = message(error) }
            return false
        }
    }

    @discardableResult
    private func perform(_ action: String, _ write: () async throws -> Void) async -> Bool {
        await perform({ _ in "Couldn’t \(action). Try again." }, write)
    }

    private func saver() throws -> ItemSaver {
        guard let saver = appState.core.itemSaver else { throw ItemSaveError.locked }
        return saver
    }

    private func openItems() throws -> ItemRepository {
        guard let items else { throw ItemSaveError.locked }
        return items
    }

    private func openVaults() throws -> VaultRepository {
        guard let vaultRepo else { throw ItemSaveError.locked }
        return vaultRepo
    }

    @discardableResult
    func create(_ item: VaultItem) async -> Bool {
        await perform(ItemSaver.message(for:)) {
            let files = try readPendingFiles(for: item)
            var created = try await saver().create(item)
            if try await attach(files, to: &created) {
                try await openItems().update(created)
            }
            selectedItemID = created.id
        }
    }

    /// Clones an item into the same vault: new ID, "(copy)" title, not a
    /// favorite, fresh timestamps. Attachment references are dropped (files are
    /// stored per originating item), and the new item is selected.
    func duplicate(itemID: String) async {
        guard let original = await item(id: itemID) else { return }
        var overview = original.overview
        overview.title = (overview.title.isEmpty ? "Untitled" : overview.title) + " (copy)"
        overview.isFavorite = false
        var copy = ItemSaver.copy(of: original)
        copy.overview = overview
        await create(copy)
    }

    /// Reads every file picked in the editor before anything is written, so an
    /// unreadable file fails the save while the old attachment is still referenced.
    private func readPendingFiles(for item: VaultItem) throws -> [UUID: (name: String, data: Data)] {
        var files: [UUID: (name: String, data: Data)] = [:]
        for field in item.details.sections.flatMap(\.fields) where field.kind == .file {
            guard let url = pendingAttachments[field.id] else { continue }
            let data = try Data(contentsOf: url)
            guard data.count <= AttachmentStore.maxFileSize else { throw AttachmentStore.AttachmentError.fileTooLarge }
            files[field.id] = (url.lastPathComponent, data)
        }
        return files
    }

    /// Encrypts the files and writes their attachment IDs into the matching `.file`
    /// fields. Returns true if anything changed.
    private func attach(_ files: [UUID: (name: String, data: Data)], to item: inout VaultItem) async throws -> Bool {
        guard !files.isEmpty else { return false }
        guard let attachments else { throw ItemSaveError.locked }
        for s in item.details.sections.indices {
            for f in item.details.sections[s].fields.indices {
                guard let file = files[item.details.sections[s].fields[f].id] else { continue }
                item.details.sections[s].fields[f].value = try await attachments.add(
                    data: file.data, filename: file.name, itemID: item.id)
            }
        }
        return true
    }

    /// Saves an edit that started from `previous`, merging it over newer changes.
    @discardableResult
    func save(_ item: VaultItem, previous: VaultItem) async -> Bool {
        await perform(ItemSaver.message(for:)) {
            let files = try readPendingFiles(for: item)
            let stillExists = try await openItems().item(id: item.id) != nil
            if stillExists {
                var edited = item
                _ = try await attach(files, to: &edited)
                try await saver().save(edited, base: previous)
            } else {
                // Deleted elsewhere: keep the edit (and its files) as a new item.
                var copy = try await saver().create(ItemSaver.copy(of: item))
                if try await attach(files, to: &copy) { try await openItems().update(copy) }
                selectedItemID = copy.id
            }
        }
    }

    func item(id: String) async -> VaultItem? {
        // nil if the vault locks meanwhile, so nothing is shown or copied after it.
        try? await appState.core.whileUnlocked { try await items?.item(id: id) } ?? nil
    }

    /// nil if the vault locks meanwhile, so no plaintext is written after the lock.
    func decryptAttachment(id: String) async -> Data? {
        try? await appState.core.whileUnlocked { try await attachments?.decrypt(attachmentID: id) } ?? nil
    }

    /// 1P8's "Open & Fill": open the site and let the browser extension
    /// fill + submit the login automatically.
    func openAndFill(itemID: String, urlString: String) {
        appState.browserBridge?.openAndFill(itemID: itemID, urlString: urlString)
    }

    func toggleFavorite(_ summary: ItemSummary) async {
        var overview = summary.overview
        overview.isFavorite.toggle()
        await perform("update favorites") { try await openItems().updateOverview(overview, itemID: summary.id) }
    }

    func setArchived(_ archived: Bool, summary: ItemSummary) async {
        var overview = summary.overview
        overview.isArchived = archived
        await perform(archived ? "archive the item" : "unarchive the item") {
            try await openItems().updateOverview(overview, itemID: summary.id)
        }
    }

    func moveToTrash(_ summary: ItemSummary) async {
        await moveToTrash(itemID: summary.id)
    }

    func moveToTrash(itemID: String) async {
        await perform("delete the item") {
            try await openItems().moveToTrash(itemID: itemID)
            if selectedItemID == itemID { selectedItemID = nil }
        }
    }

    func restoreFromTrash(_ summary: ItemSummary) async {
        await perform("restore the item") { try await openItems().restoreFromTrash(itemID: summary.id) }
    }

    func deletePermanently(_ summary: ItemSummary) async {
        await perform("delete the item") {
            try await openItems().deletePermanently(itemID: summary.id)
            if selectedItemID == summary.id { selectedItemID = nil }
        }
    }

    func emptyTrash() async {
        await perform("empty the trash") {
            try await openItems().emptyTrash()
            if case .trash = sidebarSelection { selectedItemID = nil }
        }
    }

    func move(itemID: String, toVault vaultID: String) async {
        await perform("move the item") { try await openItems().move(itemID: itemID, toVault: vaultID) }
    }

    // MARK: Vaults

    func createVault(name: String, symbolName: String, colorToken: String) async {
        await perform("create the vault") {
            try await openVaults().createVault(
                attributes: VaultAttributes(name: name, symbolName: symbolName, colorToken: colorToken))
        }
    }

    func updateVault(vaultID: String, name: String, symbolName: String, colorToken: String) async {
        await perform("save the vault") {
            try await openVaults().updateVaultAttributes(
                VaultAttributes(name: name, symbolName: symbolName, colorToken: colorToken),
                vaultID: vaultID
            )
        }
    }

    // MARK: History

    func versions(itemID: String) async -> [ItemRepository.DecryptedVersion] {
        (try? await items?.versions(itemID: itemID)) ?? []
    }

    func restoreVersion(_ version: ItemRepository.DecryptedVersion, itemID: String) async {
        await perform("restore that version") { try await openItems().restoreVersion(version, itemID: itemID) }
    }
}
