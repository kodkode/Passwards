import SwiftUI
import PasswardsCore
import PasswardsOrchestration
import os

enum SidebarFilter: Hashable {
    case allItems
    case favorites
    case watchtower
    case developer
    case category(PasswardsCore.Category)
    case tag(String)
    case vault(String)
    case archive
    case trash
    /// The results list of a search.
    case search(String)
    /// Items just moved to another vault, for the notice's View button.
    case moved([String])
    /// Changes iCloud doesn't have yet, while syncing doesn't work.
    case unsent
}

enum SortKey: String, CaseIterable, Identifiable {
    case title = "Title"
    case dateCreated = "Date Created"
    case dateEdited = "Date Modified"
    case mostUsed = "Frequently Used"
    case lastUsed = "Recently Used"
    var id: String { rawValue }

    /// The two directions, the usual one first.
    var directions: (String, String) {
        switch self {
        case .title: ("A to Z", "Z to A")
        case .dateCreated, .dateEdited: ("Newest First", "Oldest First")
        case .mostUsed: ("Most Used First", "Least Used First")
        case .lastUsed: ("Most Recent First", "Least Recent First")
        }
    }
}

/// Unlock-time cache of decrypted overviews, what the main window shows, and all
/// item mutations. Every mutation goes through the repository (encrypting) and then
/// refreshes the in-memory summaries.
///
/// Split by topic: `+Navigation` (places, selection, history), `+Lists` (what the
/// middle column shows), `+Editor`, `+Search`, `+Items`, `+Vaults` and
/// `+Collections`. Setters are internal for those files; views change state through
/// the functions there.
@Observable
final class VaultStore {
    // MARK: Data

    /// Everything in the account. What the window shows is limited to the chosen
    /// collection: use `scopedVaults` and `scopedSummaries` for that.
    var vaults: [Vault] = [] { didSet { updateScope() } }
    var summaries: [ItemSummary] = [] {
        didSet {
            summariesByID = Dictionary(summaries.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            updateScope()
        }
    }
    private(set) var summariesByID: [String: ItemSummary] = [:]

    var collections: [VaultCollection] = [] { didSet { updateScope() } }
    /// The collection the window is limited to; nil shows every vault.
    var activeCollectionID: String? { didSet { updateScope() } }
    /// The vaults of that collection; nil means all. Quick Access uses it too.
    private(set) var scopeVaultIDs: Set<String>?
    private(set) var scopedSummaries: [ItemSummary] = []
    /// Tags of items in scope that are neither archived nor deleted.
    private(set) var allTags: [String] = []

    /// False from the unlock until the items are there, so nothing says "No items".
    private(set) var isLoaded = false
    /// Items whose data is damaged, with the vault each is in. Lists leave them out.
    private(set) var unreadableItems: [String: String] = [:]
    private(set) var loadFailed = false
    @ObservationIgnored private var loadsStarted = 0
    @ObservationIgnored private var loadShown = 0
    /// How often and when items were used on this Mac.
    var usage: [String: ItemUsage] = [:] { didSet { listVersion += 1 } }
    /// Items with changes iCloud doesn't have, while syncing has a problem.
    var unsentItemIDs: Set<String> = []
    let watchtower: WatchtowerState

    // MARK: What the window shows

    /// The sidebar row. Views read `sidebarSelection`.
    var filter: SidebarFilter = .allItems
    var selection = ListSelection() {
        didSet { if selection.ids != oldValue.ids { revealedItemIDs.subtract(oldValue.ids) } }
    }
    var currentPlace = Place()
    var backPlaces: [Place] = []
    var forwardPlaces: [Place] = []
    /// Set once the saved place is back after an unlock; nothing is saved before that.
    @ObservationIgnored var placeRestored = false
    @ObservationIgnored let savedState = SavedStateWriter()

    var categoryFilter: PasswardsCore.Category? { didSet { pruneSelection() } }
    /// The list header's own "find in this list" text.
    var listFilterText = "" { didSet { pruneSelection() } }
    var listFilterShown = false
    var sortKey = SortKey(rawValue: UserDefaults.standard.string(forKey: "itemSortKey") ?? "") ?? .dateEdited {
        didSet { UserDefaults.standard.set(sortKey.rawValue, forKey: "itemSortKey") }
    }
    /// Whether the list has the usual direction for its sort (A to Z, newest first…).
    var sortAscending = UserDefaults.standard.object(forKey: "itemSortUsual") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sortAscending, forKey: "itemSortUsual") }
    }
    /// ⌘R: items whose page shows its passwords, until another item is opened.
    var revealedItemIDs: Set<String> = []
    @ObservationIgnored let optionReveal = OptionReveal()
    /// Changed through `fold`, which also saves it.
    var foldedTags: Set<String> = []

    /// The window is too narrow for the sidebar, so it opens over the content.
    var sidebarFloats = false
    var floatingSidebarShown = false
    var newItemShown = false
    var vaultSheet: VaultSheet?
    var profileShown = false
    /// The items chosen in Profile, by category.
    var profile: [String: String] = [:]
    var accountMenuShown = false
    var collectionsSheet: CollectionsRequest?
    var generatorShown = false
    /// Which vault picker is open, if any.
    var vaultPicker: VaultPickerRequest?
    /// Items waiting for the "delete permanently" confirmation.
    var deleteConfirmation: [ItemSummary] = []
    var toast: Toast?
    /// A failed write, shown as an alert by the main window.
    var errorMessage: String?
    /// The items being dragged from the list. The drag itself carries only their IDs.
    var draggedItemIDs: [String] = []

    // MARK: Search

    var searchText = "" { didSet { searchHighlight = nil } }
    /// The results under the search field are open.
    var searchPanelShown = false
    /// The row of that panel picked with the arrow keys; nil = the first.
    var searchHighlight: Int?
    /// Goes up to ask the search field to take the keyboard.
    var searchFocusRequests = 0
    /// Goes up to ask the item list to take the keyboard.
    var listFocusRequests = 0
    /// Goes up to ask the "find in this list" field to take the keyboard.
    var findFocusRequests = 0
    var searchIndex = SearchIndex() {
        didSet {
            hitCache = [:]
            listVersion += 1
        }
    }
    /// Results by search text.
    @ObservationIgnored var hitCache: [String: [SearchHit]] = [:]
    @ObservationIgnored var indexing: Task<Void, Never>?
    /// Items opened from a search, and what was searched for, most recent first.
    var recentlyFoundIDs: [String] = []
    var recentSearches: [String] = []

    /// Goes up when what the lists are made of changes (see `+Lists`).
    var listVersion = 0
    @ObservationIgnored var listCache: (key: ListKey, list: [ItemSummary])?
    @ObservationIgnored var visibleCache: (key: VisibleKey, list: [ItemSummary])?

    // MARK: Editor

    /// When set, the detail pane shows the editor. `editorPrevious` is the
    /// pre-edit snapshot (nil = creating a new item) that a save is merged against.
    /// Change them only through `beginEditing` / `beginNewItem` / `endEditing`, so
    /// the two can't get out of step.
    var developerPage = DeveloperPage.home
    var editorDraft: VaultItem?
    var editorPrevious: VaultItem?
    /// The open editor holds a draft recovered after a lock or quit.
    var editorResumed = false
    var editorContentChanged = false
    /// The draft as typed so far. Not observed: the editor works on its own copy, and
    /// this is what a rebuilt editor or "Save" in the leave question starts from.
    @ObservationIgnored var editorCurrent: VaultItem?
    var isSavingEditor = false
    /// What to do once the user has decided about the open edit; empty = not asking.
    var afterEditor: [() -> Void] = []

    /// Files picked in the editor for `.file` fields, keyed by field ID.
    /// Encrypted and attached when the item is saved (the item row must exist
    /// before attachments can reference it).
    var pendingAttachments: [UUID: URL] = [:]

    /// Writes run one after another (see `perform`).
    @ObservationIgnored var isWriting = false
    @ObservationIgnored var waitingWrites: [CheckedContinuation<Void, Never>] = []

    let appState: AppState

    init(appState: AppState) {
        self.appState = appState
        watchtower = WatchtowerState(appState: appState)
    }

    var attachments: AttachmentStore? { appState.attachmentStore }
    var items: ItemRepository? { appState.itemRepository }
    var vaultRepo: VaultRepository? { appState.vaultRepository }

    /// An error can quote a file's name or other contents, so only its kind can be read in the log.
    static func logFailure(_ action: String, _ error: Error) {
        Logger(subsystem: "com.michael.passwards", category: "vault-store").error(
            "\(action, privacy: .public) failed: \(error.kindForLog, privacy: .public) \(String(describing: error), privacy: .private)")
    }

    // MARK: Loading and locking

    func load() async {
        // Decryption requires the unlocked key store. Sync delivers remote
        // changes (onRemoteChanges → reloadFromRemote → load) that can arrive
        // while the vault is locked — decrypting then fails, and a locked vault
        // simply has nothing to load.
        guard appState.phase == .unlocked else { return }
        loadsStarted += 1
        let number = loadsStarted
        do {
            guard let loaded = try await appState.core.whileUnlocked({
                (vaults: try await vaultRepo?.allVaults() ?? [], items: try await items?.readSummaries(),
                 collections: await loadCollections(), state: placeRestored ? nil : await SavedState(appState.core))
            }), number > loadShown else { return } // a later load was faster
            loadShown = number
            vaults = loaded.vaults
            summaries = loaded.items?.values ?? []
            unreadableItems = loaded.items?.unreadable ?? [:]
            collections = loaded.collections
            isLoaded = true
            loadFailed = false
            updateSearchIndex()
            restore(loaded.state)
            dropDeletedFromView()
            watchtower.itemsLoaded(summaries)
            optionReveal.start(self)
            ItemPictures.shared.load(for: summaries, from: appState.core)
            await updateUnsent()
            await tellAboutReturnedItems()
        } catch {
            // A lock/unlock race or a single undecryptable record (e.g. a
            // foreign/corrupt CloudKit record) must never crash a password
            // manager. Log and keep whatever state we already had.
            Self.logFailure("load", error)
            if appState.phase == .unlocked { loadFailed = true }
        }
    }

    func refresh() async {
        await load()
        appState.sync.kick()
    }

    /// Reload from disk without pushing (used when remote changes arrive).
    func reloadFromRemote() async {
        await load()
    }

    /// Drops every piece of decrypted/sensitive state so locking the vault
    /// actually sheds secrets from memory. Called from `AppState.lock()`; the
    /// next unlock re-runs `load()`. Without this the shared store keeps
    /// decrypted overviews (titles, usernames, URLs) — and, if locked mid-edit,
    /// a full plaintext item including its password — resident after lock.
    func clearSecrets() {
        placeRestored = false // first: what is emptied below must not be saved
        savedState.clear()
        optionReveal.stop()
        ItemPictures.shared.clear()
        appState.sshAgent?.forgetKeys()
        vaults = []
        summaries = []
        collections = []
        activeCollectionID = nil
        collectionsSheet = nil
        accountMenuShown = false
        unsentItemIDs = []
        unreadableItems = [:]
        isLoaded = false
        loadFailed = false
        usage = [:]
        dropEditor()
        afterEditor = []
        errorMessage = nil
        toast = nil
        vaultPicker = nil
        deleteConfirmation = []
        draggedItemIDs = []
        newItemShown = false
        vaultSheet = nil
        profileShown = false
        profile = [:]
        floatingSidebarShown = false
        generatorShown = false
        revealedItemIDs = []
        foldedTags = []

        indexing?.cancel()
        indexing = nil
        searchIndex = SearchIndex()
        searchText = ""
        searchPanelShown = false
        recentlyFoundIDs = []
        recentSearches = []

        backPlaces = []
        forwardPlaces = []
        currentPlace = Place()
        filter = .allItems
        selection = ListSelection()
        listFilterText = ""
        listFilterShown = false
        categoryFilter = nil
        listCache = nil
        visibleCache = nil
        watchtower.clear()
    }

    /// Everything the window shows is worked out from this, so nothing outside the
    /// chosen collection can slip into a list, the tags or a search.
    private func updateScope() {
        let scope = activeCollection.map { collection in Set(vaults.map(\.id).filter(collection.contains(vaultID:))) }
        if scope != scopeVaultIDs { scopeVaultIDs = scope }
        scopedSummaries = scope.map { scope in summaries.filter { scope.contains($0.vaultID) } } ?? summaries
        let tags = Set(scopedSummaries.lazy.filter(\.isActive).flatMap(\.overview.tags)).sorted(by: TagTree.precedes)
        if tags != allTags { allTags = tags }
        hitCache = [:]
        listVersion += 1
    }

    func summary(_ id: String) -> ItemSummary? { summariesByID[id] }

    // MARK: Toasts

    /// A short notice at the bottom of the window, with an optional Undo button.
    func showToast(_ message: String, undo: (() async -> Void)? = nil) {
        showToast(message, actions: undo.map { [.undo($0)] } ?? [])
    }

    func showToast(_ message: String, actions: [Toast.Action]) {
        guard appState.phase == .unlocked else { return }
        let toast = Toast(message: message, actions: actions, window: ToastWindows.inFront)
        self.toast = toast
        AccessibilityNotification.Announcement(message).post()
        Task {
            try? await Task.sleep(for: .seconds(actions.isEmpty ? 2.5 : 6))
            closeToast(toast.id)
        }
    }

    func closeToast(_ id: UUID) {
        if toast?.id == id { toast = nil }
    }
}

struct Toast: Identifiable {
    let id = UUID()
    let message: String
    var actions: [Action] = []
    /// Where it shows (see `ToastWindows`); nil is the main window.
    var window: ObjectIdentifier?

    struct Action {
        let title: String
        let run: () async -> Void

        static func undo(_ run: @escaping () async -> Void) -> Action { Action(title: "Undo", run: run) }
    }
}

enum VaultSheet: Identifiable {
    case new
    case edit(Vault)
    case delete(Vault)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let vault): "edit " + vault.id
        case .delete(let vault): "delete " + vault.id
        }
    }
}

/// The move and duplicate dialogs share one sheet.
struct VaultPickerRequest: Identifiable {
    enum Purpose { case move, duplicate }
    let id = UUID()
    let purpose: Purpose
    let itemIDs: [String]
}

extension ItemSummary {
    /// Neither archived nor deleted.
    var isActive: Bool { trashedAt == nil && !overview.isArchived }
}
