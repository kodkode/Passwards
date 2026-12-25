import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Moving around: the sidebar row, the selected items, and back/forward.
///
/// Every move the user makes goes through `leavingEditor`, which asks first when an
/// edit is open. `apply` skips that; it's for moves the store makes itself.
extension VaultStore {
    struct Place: Equatable {
        var filter: SidebarFilter = .allItems
        var itemID: String?
        /// The Watchtower check whose items are listed; nil = its overview page.
        var check: WatchtowerCheck?
        var developerPage = DeveloperPage.home
        /// Only Back and Forward go to another collection; other moves stay in this one.
        var collectionID: String?
    }

    var place: Place {
        Place(filter: filter, itemID: selectedItemID, check: filter == .watchtower ? watchtower.focus : nil,
              developerPage: filter == .developer ? developerPage : .home, collectionID: activeCollectionID)
    }

    /// Setting this keeps the selected item. A sidebar click is `show`.
    var sidebarSelection: SidebarFilter {
        get { filter }
        set {
            leavingEditor { [self] in
                apply(Place(filter: newValue, itemID: selectedItemID, check: filter == newValue ? watchtower.focus : nil))
            }
        }
    }

    /// The selected item when it's the only one.
    var selectedItemID: String? {
        get { selection.single }
        set {
            leavingEditor { [self] in
                selection = ListSelection()
                if let newValue { selection.select(newValue, in: visibleIDs) }
            }
        }
    }

    /// Watchtower's overview and Developer fill the window right of the sidebar.
    var showsFullPage: Bool {
        guard editorDraft == nil, selection.ids.isEmpty else { return false }
        return filter == .developer || (filter == .watchtower && watchtower.focus == nil)
    }

    func toggleSidebar() {
        accountMenuShown = false // it hangs from the sidebar
        if sidebarFloats {
            floatingSidebarShown.toggle()
        } else {
            let shown = UserDefaults.standard.object(forKey: "sidebarShown") as? Bool ?? true
            UserDefaults.standard.set(!shown, forKey: "sidebarShown")
            floatingSidebarShown = false
        }
    }

    // MARK: Going places

    /// Sidebar click: opens the list with nothing selected. On the row that is
    /// already open it goes back to the top level, e.g. from a Watchtower item to
    /// the Watchtower page.
    func show(_ filter: SidebarFilter) {
        watchtower.subpage = nil
        let target = Place(filter: filter, collectionID: activeCollectionID)
        guard target != place || editorDraft != nil || selection.ids.count > 1 else { return }
        leavingEditor { [self] in
            // From an item window, which can show an item the collection leaves out.
            if !exists(filter) { useCollection(nil) }
            apply(target)
        }
    }

    /// Opens an item from anywhere, in the current list if it's there.
    func open(_ itemID: String) {
        leavingEditor { [self] in reveal(itemID) }
    }

    /// Changes what the window shows, without asking about an open edit.
    func apply(_ target: Place) {
        // A write that finished after a lock must not leave a tag or item behind.
        guard appState.phase == .unlocked else { return }
        let newList = target.filter != filter || (target.filter == .watchtower && target.check != watchtower.focus)
        if newList {
            listFilterText = ""
            listFilterShown = false
            categoryFilter = nil
            if case .search(let text) = target.filter { searchText = text } else { searchText = "" }
        }
        searchPanelShown = false
        floatingSidebarShown = false
        accountMenuShown = false
        watchtower.focus = target.check
        developerPage = target.developerPage
        filter = target.filter
        selection = ListSelection()
        guard let id = target.itemID else { return }
        if !visibleIDs.contains(id) {
            categoryFilter = nil
            listFilterText = ""
        }
        selection.select(id, in: visibleIDs)
    }

    /// Selects an item, switching to a list that has it if this one doesn't.
    func reveal(_ itemID: String) {
        if !visibleIDs.contains(itemID) {
            guard let summary = summary(itemID) else { return }
            if !isInScope(summary) { useCollection(nil) }
            apply(Place(filter: summary.trashedAt != nil ? .trash : summary.overview.isArchived ? .archive : .allItems))
            categoryFilter = nil
            listFilterText = ""
        }
        selection.select(itemID, in: visibleIDs)
    }

    // MARK: Selecting rows

    var visibleIDs: [String] { visibleSummaries.map(\.id) }

    /// The items commands act on. Only rows still in the list count, so nothing
    /// happens to an item the user can't see; a single open item always counts.
    var selectedSummaries: [ItemSummary] {
        if let selectedItemID { return summary(selectedItemID).map { [$0] } ?? [] }
        guard !selection.ids.isEmpty else { return [] }
        return visibleSummaries.filter { selection.ids.contains($0.id) }
    }

    /// What menu commands act on: the item of the window in front, or the list's
    /// selection. Nothing while a new item is being written or another window is up.
    var commandItems: [ItemSummary] {
        switch AppWindows.shared.front {
        case .item(let id): summary(id).map { [$0] } ?? []
        case .main: editorDraft != nil && editorPrevious == nil ? [] : selectedSummaries
        case .other: []
        }
    }

    func click(_ id: String, modifiers: EventModifiers = []) {
        // The row whose item is being edited is already open.
        if modifiers.isDisjoint(with: [.command, .shift]), editorPrevious?.id == id { return }
        leavingEditor { [self] in
            if modifiers.contains(.shift) {
                selection.extend(to: id, in: visibleIDs)
            } else if modifiers.contains(.command) {
                selection.toggle(id, in: visibleIDs)
            } else {
                selection.select(id, in: visibleIDs)
            }
        }
    }

    /// Moves the keyboard to the list, on its first row if none is selected. False if
    /// there is no list, or it's empty.
    @discardableResult
    func focusList() -> Bool {
        guard !showsFullPage, let first = visibleIDs.first else { return false }
        if selection.ids.isEmpty { click(first) }
        listFocusRequests += 1
        return true
    }

    func moveSelection(by step: Int, extending: Bool) {
        leavingEditor { [self] in selection.move(by: step, extending: extending, in: visibleIDs) }
    }

    func selectAll() {
        leavingEditor { [self] in selection.selectAll(visibleIDs) }
    }

    /// A multi-selection never includes rows the list no longer shows.
    func pruneSelection() {
        if selection.ids.count > 1 { selection.prune(to: Set(visibleIDs)) }
    }

    /// After items left the list (archived, deleted, moved…): nothing stays open
    /// that isn't there, and arrow keys carry on from the same spot.
    func deselectMissing() {
        let visible = Set(visibleIDs)
        if selection.ids.isDisjoint(with: visible) { selection.deselect() } else { selection.prune(to: visible) }
    }

    /// After a load: an item or list that no longer exists can't stay open.
    func dropDeletedFromView() {
        let existing = Set(summaries.map(\.id))
        if !selection.ids.isSubset(of: existing) { selection.prune(to: existing) }
        leaveMissingList()
        pruneSelection()
        recentlyFoundIDs.removeAll { !existing.contains($0) }
        for (category, id) in profile where !existing.contains(id) { setProfile(nil, for: .init(rawValue: category)) }
    }

    /// The open item stays, e.g. after an edit that took the tag off it.
    func leaveMissingList() {
        if !exists(filter) { apply(Place(itemID: selectedItemID)) }
    }

    func exists(_ filter: SidebarFilter) -> Bool {
        switch filter {
        case .vault(let id): scopedVaults.contains { $0.id == id }
        case .tag(let tag): scopedSummaries.contains { $0.overview.tags.contains { TagPath.contains(tag, $0) } }
        case .unsent: !scopedUnsentIDs.isEmpty
        default: true
        }
    }

    // MARK: Back / forward

    var canGoBack: Bool { !backPlaces.isEmpty }
    var canGoForward: Bool { !forwardPlaces.isEmpty }

    /// Called whenever `place` changes; a no-op for moves made by back/forward.
    /// Selecting several items isn't a place.
    func recordPlace() {
        guard appState.phase == .unlocked, selection.ids.count < 2, place != currentPlace else { return }
        backPlaces = (backPlaces + [currentPlace]).suffix(50)
        forwardPlaces = []
        currentPlace = place
        saveLastPlace()
    }

    func goBack() {
        leavingEditor { [self] in
            guard let target = backPlaces.popLast() else { return }
            forwardPlaces.append(currentPlace)
            goThroughHistory(to: target)
        }
    }

    func goForward() {
        leavingEditor { [self] in
            guard let target = forwardPlaces.popLast() else { return }
            backPlaces.append(currentPlace)
            goThroughHistory(to: target)
        }
    }

    private func goThroughHistory(to target: Place) {
        if activeCollectionID != target.collectionID { useCollection(target.collectionID) }
        let target = existing(target)
        currentPlace = target
        apply(target)
        saveLastPlace()
    }

    /// What is left of an earlier place: its list or item may have been deleted, or
    /// not be in the collection.
    func existing(_ place: Place) -> Place {
        var place = place
        place.collectionID = activeCollectionID
        if !exists(place.filter) { place.filter = .allItems }
        if let item = place.itemID.map(summary) {
            let isShown = if case .moved = place.filter { true } else { item.map(isInScope) ?? false }
            if item == nil || !isShown { place.itemID = nil }
        }
        return place
    }

    // MARK: Last place

    private func saveLastPlace() {
        guard placeRestored else { return }
        let current = currentPlace
        let (section, value): (String, String?) = switch current.filter {
        case .allItems, .moved, .unsent: ("all", nil)
        case .favorites: ("favorites", nil)
        case .watchtower: ("watchtower", current.check?.rawValue)
        case .developer: ("developer", nil)
        case .archive: ("archive", nil)
        case .trash: ("trash", nil)
        case .category(let category): ("category", category.rawValue)
        case .tag(let tag): ("tag", tag)
        case .vault(let id): ("vault", id)
        case .search(let text): ("search", text)
        }
        let place = SavedPlace(section: section, value: value, itemID: current.itemID)
        savedState.save("place", in: appState.core.uiState) { try await $0.set(place, for: .lastPlace) }
    }

    /// Once after each unlock, when the items are there.
    func restore(_ state: SavedState?) {
        guard !placeRestored, appState.phase == .unlocked else { return }
        placeRestored = true
        UserDefaults.standard.removeObject(forKey: "lastPlace") // where older versions kept it, not encrypted
        guard let state else { return }
        usage = state.usage
        recentlyFoundIDs = state.recentItems
        recentSearches = state.recentSearches
        foldedTags = Set(state.foldedTags)
        profile = state.profile
        guard place == Place() else {
            // Something was opened already, e.g. from Quick Access. It stays, in the
            // collection if that has it.
            useCollection(state.collectionID)
            if existing(place) != place { useCollection(nil) }
            return
        }
        var target = Place(filter: .allItems, collectionID: state.collectionID)
        if let saved = state.place {
            target.itemID = saved.itemID
            switch (saved.section, saved.value) {
            case ("favorites", _): target.filter = .favorites
            case ("watchtower", let check):
                target.filter = .watchtower
                target.check = check.flatMap(WatchtowerCheck.init)
            case ("developer", _): target.filter = .developer
            case ("archive", _): target.filter = .archive
            case ("trash", _): target.filter = .trash
            case ("category", let name?): target.filter = .category(.init(rawValue: name))
            case ("tag", let tag?): target.filter = .tag(tag)
            case ("vault", let id?): target.filter = .vault(id)
            case ("search", let text?): target.filter = .search(text)
            default: break
            }
        }
        goThroughHistory(to: target)
    }

    // MARK: Folded tags

    func fold(_ tag: String, _ folded: Bool) {
        if folded { foldedTags.insert(tag) } else { foldedTags.remove(tag) }
        saveFoldedTags()
    }

    /// Makes a nested tag visible.
    func unfold(to tag: String) {
        let parents = TagTree.ancestors(of: tag)
        guard !foldedTags.isDisjoint(with: parents) else { return }
        foldedTags.subtract(parents)
        saveFoldedTags()
    }

    func saveFoldedTags() {
        guard placeRestored else { return }
        let tags = foldedTags.sorted()
        savedState.save("folded", in: appState.core.uiState) { try await $0.set(tags, for: .foldedTags) }
    }
}
