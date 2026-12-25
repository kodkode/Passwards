import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// What the sidebar and the middle column show, limited to the chosen collection.
extension VaultStore {
    // MARK: Sidebar

    var scopedVaults: [Vault] { scopeVaultIDs.map { scope in vaults.filter { scope.contains($0.id) } } ?? vaults }

    func isInScope(_ summary: ItemSummary) -> Bool { scopeVaultIDs?.contains(summary.vaultID) ?? true }

    var tagTree: [TagNode] { TagTree.build(allTags) }

    /// Categories that have items, for the sidebar's optional section.
    var usedCategories: [PasswardsCore.Category] {
        Set(scopedSummaries.lazy.filter(\.isActive).map(\.overview.category)).sorted { $0.displayName < $1.displayName }
    }

    /// The Watchtower report about the items in scope.
    var watchtowerReport: WatchtowerReport {
        scopeVaultIDs == nil ? watchtower.report : watchtower.report.limited(to: Set(scopedSummaries.map(\.id)))
    }

    /// Items with at least one Watchtower problem.
    var watchtowerItemCount: Int {
        watchtowerReport.flagged.values.reduce(into: Set<String>()) { $0.formUnion($1) }.count
    }

    /// Items with changes iCloud doesn't have.
    var scopedUnsentIDs: Set<String> {
        unsentItemIDs.isEmpty ? [] : unsentItemIDs.intersection(scopedSummaries.map(\.id))
    }

    var trashedItems: [ItemSummary] { scopedSummaries.filter { $0.trashedAt != nil } }

    func vaultName(_ id: String) -> String {
        vaults.first(where: { $0.id == id })?.attributes.name ?? "Vault"
    }

    // MARK: The list

    /// What the current list depends on. Lists are read several times per update and
    /// on every key press, so they are kept until one of these changes.
    struct ListKey: Equatable {
        let filter: SidebarFilter
        let ids: Set<String>
        let sortKey: SortKey
        let ascending: Bool
        let version: Int
    }

    struct VisibleKey: Equatable {
        let list: ListKey
        let category: PasswardsCore.Category?
        let find: String
    }

    /// Lists that are a set of items rather than a rule.
    private var fixedIDs: Set<String> {
        switch filter {
        case .watchtower:
            let checks = watchtower.focus.map { [$0] } ?? WatchtowerCheck.allCases
            return checks.reduce(into: []) { $0.formUnion(watchtower.report.items(for: $1)) }
        case .moved(let ids): return Set(ids)
        case .unsent: return unsentItemIDs
        default: return []
        }
    }

    private var listKey: ListKey {
        ListKey(filter: filter, ids: fixedIDs, sortKey: sortKey, ascending: sortAscending, version: listVersion)
    }

    /// The sidebar row mapped to the shared, navigation-free `VaultFilter`.
    private func query(for key: ListKey) -> VaultFilter {
        switch key.filter {
        case .allItems: .allItems
        case .favorites: .favorites
        case .watchtower: .flagged(key.ids)
        case .developer, .search: .items([])
        case .category(let category): .category(category)
        case .tag(let tag): .tag(tag)
        case .vault(let id): .vault(id)
        case .archive: .archive
        case .trash: .trash
        case .moved, .unsent: .items(key.ids)
        }
    }

    /// The current list before the category menu and "find in this list" narrow it.
    private func listed(_ key: ListKey) -> [ItemSummary] {
        if case .search(let text) = key.filter { return searchHits(for: text).map(\.summary) }
        if let listCache, listCache.key == key { return listCache.list }
        let sort: VaultSortKey = switch key.sortKey {
        case .title: .title
        case .dateCreated: .dateCreated
        case .dateEdited, .mostUsed, .lastUsed: .dateEdited
        }
        // Moved items show even if their new vault isn't in the collection.
        let all = if case .moved = key.filter { summaries } else { scopedSummaries }
        var list = VaultQuery.filteredSorted(
            all, filter: query(for: key), search: "", categoryFilter: nil, sortKey: sort, ascending: key.ascending)
        switch key.sortKey {
        case .mostUsed: list = sortedByUsage(list) { Double(usage[$0.id]?.count ?? 0) }
        case .lastUsed: list = sortedByUsage(list) { usage[$0.id]?.lastUsed.timeIntervalSinceReferenceDate ?? -.infinity }
        case .title, .dateCreated, .dateEdited: break
        }
        listCache = (key, list)
        return list
    }

    /// Items used equally often keep the order they had, newest first.
    private func sortedByUsage(_ list: [ItemSummary], _ value: (ItemSummary) -> Double) -> [ItemSummary] {
        list.enumerated().map { (value($0.element), $0) }.sorted { a, b in
            if a.0 != b.0 { return sortAscending ? a.0 > b.0 : a.0 < b.0 }
            return a.1.offset < b.1.offset
        }.map(\.1.element)
    }

    /// Items shown for the current sidebar row, category menu and find field.
    var visibleSummaries: [ItemSummary] {
        let key = VisibleKey(list: listKey, category: categoryFilter, find: listFilterText)
        if let visibleCache, visibleCache.key == key { return visibleCache.list }
        var visible = listed(key.list)
        if let category = key.category { visible = visible.filter { $0.overview.category == category } }
        let query = SearchQuery(key.find)
        if !query.terms.isEmpty { visible = visible.filter { searchIndex.contains(query, itemID: $0.id) } }
        visibleCache = (key, visible)
        return visible
    }

    /// List sections: letters for the title sort, months for the date sorts, none
    /// for search results and usage.
    func grouped(_ visible: [ItemSummary]) -> [(header: String?, items: [ItemSummary])] {
        guard !visible.isEmpty else { return [] }
        if isSearchResults { return [(nil, visible)] }
        return switch sortKey {
        case .title: VaultQuery.groupedByLetter(visible)
        case .dateEdited: VaultQuery.grouped(visible, sortKey: .dateEdited)
        case .dateCreated: VaultQuery.grouped(visible, sortKey: .dateCreated)
        case .mostUsed, .lastUsed: [(nil, visible)]
        }
    }

    /// Categories in the current list, for the menu above it.
    var listCategories: [PasswardsCore.Category] {
        Set(listed(listKey).map(\.overview.category)).sorted { $0.displayName < $1.displayName }
    }

    /// The words to mark in the list: those searched for, or typed in the find field.
    var markedWords: SearchQuery? {
        if !listFilterText.isEmpty { return SearchQuery(listFilterText) }
        if case .search(let text) = filter { return SearchQuery(text) }
        return nil
    }

    var listTitle: String {
        switch filter {
        case .allItems: activeCollection?.name ?? "All Items"
        case .favorites: "Favorites"
        case .watchtower: watchtower.focus?.displayName ?? "Watchtower"
        case .developer: "Developer"
        case .category(let c): c.displayName
        case .tag(let t): t
        case .vault(let id): vaultName(id)
        case .archive: "Archive"
        case .trash: "Recently Deleted"
        case .search: "Search Results"
        case .moved: "Moved Items"
        case .unsent: "Offline Items"
        }
    }

    // MARK: Offline items

    /// Looks up which changes are waiting, when syncing has a problem.
    func updateUnsent() async {
        // Trying again says nothing yet about whether it works.
        guard appState.phase == .unlocked, appState.sync.status != .syncing else { return }
        var waiting: Set<String> = []
        if appState.syncNeedsAttention, let items {
            guard let ids = try? await appState.core.whileUnlocked({ try await items.pendingItemIDs() }) else { return }
            waiting = ids
        }
        if waiting != unsentItemIDs { unsentItemIDs = waiting }
        leaveMissingList()
    }
}
