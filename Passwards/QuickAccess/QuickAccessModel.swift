import AppKit
import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// What Quick Access shows and does. The panel is reused, so everything typed or
/// decrypted lives here and is dropped by `reset` on hiding and on locking.
@Observable
final class QuickAccessModel {
    enum Page: Equatable {
        case results
        /// Everything that can be done with one item.
        case actions
        /// One value in big letters.
        case largeType(label: String, value: String)
    }

    let appState: AppState
    let unlock: UnlockModel
    @ObservationIgnored var hide: () -> Void = {}

    var text = "" { didSet { if text != oldValue { textChanged() } } }
    private(set) var page = Page.results
    private(set) var rows: [Row] = []
    private(set) var selection = 0
    /// The item whose actions are shown, decrypted.
    private(set) var item: VaultItem?
    private(set) var actionSelection = 0
    /// Why nothing happened, in place of the shortcuts at the bottom.
    private(set) var notice: String?
    /// Goes up when the search field should take the keyboard again.
    private(set) var focusRequests = 0

    @ObservationIgnored private var usage: [String: ItemUsage] = [:]
    @ObservationIgnored private var frontApp: String?
    /// Changes with every `reset`, so that nothing still loading fills it again.
    @ObservationIgnored private var opening = 0

    struct Row: Identifiable {
        let summary: ItemSummary
        /// Why it was found, when the title doesn't say.
        let detail: String
        var id: String { summary.id }
        var title: String { summary.overview.title.isEmpty ? "Untitled" : summary.overview.title }
    }

    init(appState: AppState) {
        self.appState = appState
        unlock = UnlockModel(appState: appState)
    }

    // MARK: State

    var store: VaultStore? { appState.phase == .unlocked ? appState.vaultStore : nil }
    /// Unlocked, but the items are still being decrypted.
    var isLoading: Bool { appState.phase == .loading || (appState.phase == .unlocked && store?.isLoaded != true) }
    var selected: Row? { rows.indices.contains(selection) ? rows[selection] : nil }
    var isShowingItem: Bool { page != .results }

    /// The panel is about to appear over `app`.
    func prepare(frontApp app: String?) {
        reset()
        frontApp = app
        unlock.refresh()
        reload()
    }

    /// Drops everything typed and decrypted.
    func reset() {
        opening += 1
        text = ""
        page = .results
        item = nil
        rows = []
        selection = 0
        notice = nil
        usage = [:]
        frontApp = nil
        unlock.clear()
    }

    /// After showing, unlocking, or a change of the items.
    func reload() {
        guard store?.isLoaded == true else { return rows = [] }
        let opening = opening
        Task {
            let used = await appState.core.whileUnlocked { (try? await appState.core.itemUsage?.all()) ?? [:] } ?? [:]
            guard opening == self.opening else { return }
            usage = used
            updateRows()
        }
        updateRows()
        requestFocus()
    }

    func requestFocus() { focusRequests += 1 }

    /// Just unlocked, or something was saved, here or on another device.
    func itemsChanged() {
        guard store?.isLoaded == true else { return }
        if usage.isEmpty { reload() } else { updateRows() }
        if let item { refresh(item) }
    }

    /// The open item was changed or deleted elsewhere: never copy an old password.
    private func refresh(_ old: VaultItem) {
        guard let summary = store?.summary(old.id), summary.trashedAt == nil else { return closeItem() }
        guard summary.updatedAt != old.updatedAt else { return }
        let opening = opening
        Task {
            let new = await store?.item(id: old.id)
            guard opening == self.opening, store != nil, item?.id == old.id else { return }
            guard let new else { return closeItem() }
            item = new
            page = .actions // big letters would still show the old value
            actionSelection = min(actionSelection, max(actions.count - 1, 0))
        }
    }

    private func textChanged() {
        if isShowingItem { closeItem() }
        updateRows(keepingSelection: false) // the best match
    }

    private func updateRows(keepingSelection: Bool = true) {
        guard let store else { return rows = [] }
        let selectedID = keepingSelection ? selected?.id : nil
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            let items = store.summaries.filter { $0.trashedAt == nil && !$0.overview.isArchived && store.isInScope($0) }
            rows = QuickAccessLogic.suggestions(items, usage: usage, frontApp: frontApp)
                .map { Row(summary: $0, detail: $0.overview.subtitle) }
        } else {
            rows = store.searchHits(for: query).filter { $0.summary.trashedAt == nil }
                .map { Row(summary: $0.summary, detail: $0.detail.isEmpty ? $0.summary.overview.subtitle : $0.detail) }
        }
        selection = rows.firstIndex { $0.id == selectedID } ?? 0
        notice = nil
    }

    // MARK: Collections

    /// 0 is every vault, then the collections in their order, as in the main window.
    func selectScope(_ index: Int) {
        guard let store else { return }
        if index == 0 { showCollection(nil) } else if store.collections.indices.contains(index - 1) { showCollection(store.collections[index - 1].id) }
    }

    /// The choice is shared with the main window, but doesn't bring that up.
    func showCollection(_ id: String?) {
        guard let store else { return }
        if id != store.activeCollectionID {
            store.useCollection(id)
            store.leaveMissingList()
            store.deselectMissing()
            if isShowingItem { closeItem() }
            updateRows(keepingSelection: false)
            AccessibilityNotification.Announcement(store.activeCollection?.name ?? "All Vaults").post()
        }
        requestFocus()
    }

    // MARK: Moving around

    func move(by step: Int) {
        notice = nil
        if page == .actions {
            let actions = actions
            actionSelection = QuickAccessLogic.step(from: actionSelection, by: step, count: actions.count)
            if actions.indices.contains(actionSelection) { AccessibilityNotification.Announcement(actions[actionSelection].title).post() }
        } else if page == .results {
            selection = QuickAccessLogic.step(from: selection, by: step, count: rows.count)
            if let selected { AccessibilityNotification.Announcement("\(selected.title), \(selected.detail)").post() }
        }
    }

    func select(_ row: Row) {
        if let index = rows.firstIndex(where: { $0.id == row.id }) { selection = index }
    }

    func selectAction(_ index: Int) { actionSelection = index }

    /// → on a result.
    func showActions() {
        guard page == .results else { return }
        withSelectedItem { item in
            self.item = item
            self.actionSelection = 0
            self.page = .actions
        }
    }

    /// ← on an item's actions.
    func back() {
        if case .largeType = page { page = .actions } else { closeItem() }
    }

    private func closeItem() {
        page = .results
        item = nil
    }

    func escape() {
        switch QuickAccessLogic.escape(isShowingItem: isShowingItem, text: text) {
        case .back: back()
        case .clear: text = ""
        case .close: hide()
        }
    }

    /// Return.
    func submit() {
        switch page {
        case .actions: if actions.indices.contains(actionSelection) { perform(actions[actionSelection].kind) }
        case .largeType: back()
        case .results: if let selected { perform(Self.fills(selected.summary) ? .openAndFill : .showInApp) }
        }
    }

    // MARK: Actions

    struct Action: Identifiable {
        enum Kind: Hashable {
            case copyPrimary, copyPassword, copyCode, copyField(UUID)
            case largeType(UUID)
            case openAndFill, openWindow, showInApp
        }
        let kind: Kind
        let title: String
        var shortcut = ""
        var id: Kind { kind }
        var opens: Bool { [.openAndFill, .openWindow, .showInApp].contains(kind) }
    }

    /// Whether Return opens the website and fills the login in.
    static func fills(_ summary: ItemSummary) -> Bool {
        let overview = summary.overview
        return overview.category == .login && overview.strengthBucket != nil
            && overview.allWebsites.contains { WebAddress.url($0) != nil }
    }

    /// For the item that is open, made from its own fields.
    var actions: [Action] {
        guard let item, let summary = store?.summary(item.id) else { return [] }
        let password = item.details.firstField(withPurpose: .password)
        let code = item.details.firstField(ofKind: .otp)
        let primary = VaultQuery.primaryField(of: item)
        var result: [Action] = []
        func has(_ field: ItemField?) -> Bool { field?.value.isEmpty == false }

        if let primary, primary.id != password?.id { result.append(Action(kind: .copyPrimary, title: "Copy \(Self.name(primary))", shortcut: "⌘C")) }
        if has(password) { result.append(Action(kind: .copyPassword, title: "Copy \(Self.name(password!))", shortcut: "⇧⌘C")) }
        if has(code) { result.append(Action(kind: .copyCode, title: "Copy \(Self.name(code!))", shortcut: "⌥⌘C")) }
        let named = [primary?.id, password?.id, code?.id].compactMap(\.self)
        for field in item.details.sections.flatMap(\.fields) where !named.contains(field.id) && Self.isCopyable(field) {
            result.append(Action(kind: .copyField(field.id), title: "Copy \(Self.name(field))"))
        }
        if let shown = [password, primary].compactMap(\.self).first(where: { !$0.value.isEmpty && $0.kind != .otp }) {
            result.append(Action(kind: .largeType(shown.id), title: "Show \(Self.name(shown)) in Large Type"))
        }
        if Self.fills(summary) { result.append(Action(kind: .openAndFill, title: "Open and Fill in Browser", shortcut: "⌥↩")) }
        result.append(Action(kind: .openWindow, title: "Open in New Window", shortcut: "⌘O"))
        result.append(Action(kind: .showInApp, title: "Show in Passwards", shortcut: "⇧⌘O"))
        return result
    }

    private static func isCopyable(_ field: ItemField) -> Bool {
        guard !field.value.isEmpty else { return false }
        return switch field.kind {
        case .file, .linkedItem, .otp, .unknown: false
        default: true
        }
    }

    private static func name(_ field: ItemField) -> String {
        if field.kind == .otp { return "One-Time Password" }
        let label = field.label.isEmpty ? field.kind.displayName : field.label
        return label.prefix(1).uppercased() + label.dropFirst()
    }

    func perform(_ kind: Action.Kind) {
        guard let store, let id = item?.id ?? selected?.id, let summary = store.summary(id) else { return }
        let itemActions = ItemActions(store: store, items: [summary])
        switch kind {
        case .copyPrimary:
            copy(missing: summary.overview.category == .login ? "This login has no username" : "There’s nothing to copy in this item", VaultQuery.primaryField)
        case .copyPassword:
            copy(missing: "This item has no password") { $0.details.firstField(withPurpose: .password) }
        case .copyCode:
            copy(missing: "This item has no one-time password") { $0.details.firstField(ofKind: .otp) }
        case .copyField(let fieldID):
            copy(missing: "That field is empty") { $0.details.sections.flatMap(\.fields).first { $0.id == fieldID } }
        case .largeType(let fieldID):
            guard let field = item?.details.sections.flatMap(\.fields).first(where: { $0.id == fieldID }) else { return }
            store.recordUse(id)
            page = .largeType(label: Self.name(field), value: field.value)
        case .openAndFill:
            guard Self.fills(summary) else { return notice = "This item has no website to open and fill" }
            hide()
            itemActions.openAndFill()
        case .openWindow:
            hide()
            NSApp.activate()
            itemActions.openInWindow()
        case .showInApp:
            hide()
            store.open(id)
            AppWindows.shared.showMain()
        }
    }

    /// Copies and gets out of the way, or says why it couldn't.
    private func copy(missing: String, _ field: @escaping (VaultItem) -> ItemField?) {
        withSelectedItem { item in
            guard let store = self.store else { return }
            guard let field = field(item), !field.value.isEmpty else { return self.notice = missing }
            if field.kind == .otp, TOTPGenerator(userInput: field.value) == nil {
                return self.notice = "This one-time password isn’t set up correctly"
            }
            ItemActions.copy(field, of: item.id, store: store)
            self.hide()
        }
    }

    /// Decrypts the item when needed; nothing happens if the vault locks, the panel
    /// closes or another row is selected meanwhile.
    private func withSelectedItem(_ action: @escaping (VaultItem) -> Void) {
        if let item { return action(item) }
        guard let store, let id = selected?.id else { return }
        let opening = opening
        Task {
            guard let item = await store.item(id: id), opening == self.opening,
                  self.store != nil, selected?.id == id else { return }
            action(item)
        }
    }
}
