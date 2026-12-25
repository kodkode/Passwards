import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Searching everything in scope: the panel under the search field and the results list.
extension VaultStore {
    /// A row of the panel under the search field.
    enum SearchRow: Identifiable {
        case suggestion(SearchQuery.Suggestion)
        case item(SearchHit)
        /// An earlier search.
        case recent(String)
        /// A vault, tag or category whose name matches.
        case list(SidebarFilter, name: String, kind: String)
        case showAll(count: Int)

        var id: String {
            switch self {
            case .suggestion(let suggestion): "suggestion " + suggestion.id
            case .item(let hit): "item " + hit.id
            case .recent(let text): "recent " + text
            case .list(let filter, _, _): "list \(filter)" // two vaults can share a name
            case .showAll: "all"
            }
        }
    }

    // MARK: Index

    /// Takes over the loaded items at once, then reads the details of new and changed
    /// ones in the background. Memory only; `clearSecrets` drops it.
    func updateSearchIndex() {
        searchIndex.update(summaries)
        indexing?.cancel()
        let stale = searchIndex.staleIDs
        guard !stale.isEmpty, let items else { return }
        indexing = Task { [weak self, core = appState.core] in
            let read = try? await core.whileUnlocked { () -> [VaultItem] in
                if stale.count > 25 {
                    let wanted = Set(stale)
                    return try await items.allItems().filter { wanted.contains($0.id) }
                }
                var changed: [VaultItem] = []
                for id in stale {
                    try Task.checkCancellation()
                    if let item = try await items.item(id: id) { changed.append(item) }
                }
                return changed
            }
            guard let read, !Task.isCancelled else { return }
            let details = await Task.detached(priority: .userInitiated) { SearchIndex.Details(of: read) }.value
            guard let self, !Task.isCancelled, appState.phase == .unlocked else { return }
            searchIndex.add(details)
        }
    }

    // MARK: Results

    private var vaultNames: [String: String] {
        Dictionary(uniqueKeysWithValues: scopedVaults.map { ($0.id, $0.attributes.name) })
    }

    /// Items in scope matching `text`, best match first.
    func searchHits(for text: String) -> [SearchHit] {
        _ = listVersion // observed even when the result is cached
        if let hits = hitCache[text] { return hits }
        var hits = searchIndex.search(SearchQuery(text), vaultNames: vaultNames)
        if scopeVaultIDs != nil { hits.removeAll { !isInScope($0.summary) } }
        // Two are in use while typing in the results: those listed and those in the panel.
        if hitCache.count > 3 { hitCache = [:] }
        hitCache[text] = hits
        return hits
    }

    var isSearchResults: Bool { if case .search = filter { true } else { false } }

    /// Why an item is in the results list, when its title doesn't say.
    func searchDetails() -> [String: String] {
        guard case .search(let text) = filter else { return [:] }
        return Dictionary(uniqueKeysWithValues: searchHits(for: text).map { ($0.id, $0.detail) })
    }

    /// Items first, then the lists that match by name.
    var searchRows: [SearchRow] {
        let text = searchText.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            return recentlyFoundIDs.compactMap(summary).filter { $0.isActive && isInScope($0) }.prefix(6)
                .map { .item(SearchHit(summary: $0, detail: $0.overview.subtitle)) }
                + recentSearches.prefix(4).map(SearchRow.recent)
        }
        let suggestions = SearchQuery.suggestions(
            for: searchText, tags: allTags, categories: usedCategories.map(\.displayName), vaults: scopedVaults.map(\.attributes.name))
        let hits = searchHits(for: text)
        return suggestions.prefix(6).map(SearchRow.suggestion)
            + hits.prefix(suggestions.isEmpty ? 7 : 4).map(SearchRow.item)
            + (hits.isEmpty ? [] : [.showAll(count: hits.count)])
            + matchingLists(text)
    }

    private func matchingLists(_ text: String) -> [SearchRow] {
        let wanted = SearchQuery.fold(text)
        guard !wanted.hasPrefix("=") else { return [] }
        func matches(_ name: String) -> Bool { SearchQuery.fold(name).contains(wanted) }
        let tags = allTags.lazy.filter(matches).prefix(3).map { SearchRow.list(.tag($0), name: $0, kind: "Tag") }
        let vaults = scopedVaults.lazy.filter { matches($0.attributes.name) }.prefix(2)
            .map { SearchRow.list(.vault($0.id), name: $0.attributes.name, kind: "Vault") }
        let categories = usedCategories.lazy.filter { matches($0.displayName) }.prefix(2)
            .map { SearchRow.list(.category($0), name: $0.displayName, kind: "Category") }
        return Array(tags) + Array(vaults) + Array(categories)
    }

    // MARK: Actions

    /// Typing in the field. Emptying it leaves the results list.
    func typeSearch(_ text: String) {
        guard text != searchText else { return }
        if isSearchResults, text.trimmingCharacters(in: .whitespaces).isEmpty {
            leavingEditor { [self] in
                leaveSearch()
                searchPanelShown = true
            }
        } else {
            searchText = text
            searchPanelShown = true
        }
    }

    /// ⌘F. Inside a vault, tag, category or Favorites it starts with that filter.
    func startSearch() {
        AppWindows.shared.showMain()
        if searchText.isEmpty {
            let scope: SearchQuery.Filter? = switch filter {
            case .vault(let id): .vault(vaultName(id))
            case .tag(let tag): .tag(tag)
            case .category(let category): .category(category.displayName)
            case .favorites: .favorite
            default: nil
            }
            if let scope { searchText = SearchQuery.text(for: scope) + " " }
        }
        searchPanelShown = true
        searchFocusRequests += 1
    }

    /// ⌥⌘F
    func findInList() {
        AppWindows.shared.showMain()
        listFilterShown = true
        findFocusRequests += 1
    }

    /// The row Return opens. An empty field has none until an arrow key is pressed.
    func highlightedRow(in rows: [SearchRow]) -> Int? {
        if let searchHighlight { return rows.indices.contains(searchHighlight) ? searchHighlight : nil }
        return rows.isEmpty || searchText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : 0
    }

    func moveSearchHighlight(by step: Int) {
        let rows = searchRows
        guard !rows.isEmpty else { return }
        searchPanelShown = true
        searchHighlight = highlightedRow(in: rows).map { ($0 + step + rows.count) % rows.count } ?? (step > 0 ? 0 : rows.count - 1)
    }

    /// Return: the highlighted row. An item opens inside the full results list.
    func submitSearch() {
        let rows = searchRows
        if searchPanelShown, let index = highlightedRow(in: rows) { choose(rows[index]) } else { showSearchResults() }
    }

    func choose(_ row: SearchRow) {
        switch row {
        case .suggestion(let suggestion):
            searchText = suggestion.completed
            searchFocusRequests += 1
        case .item(let hit):
            let text = searchText.trimmingCharacters(in: .whitespaces)
            leavingEditor { [self] in
                rememberFound(hit.id)
                rememberSearch(text)
                // From the recent items there is no search to show.
                if text.isEmpty { reveal(hit.id); searchPanelShown = false } else { apply(Place(filter: .search(text), itemID: hit.id)) }
                listFocusRequests += 1
            }
        case .recent(let text):
            searchText = text
            showSearchResults()
        case .list(let filter, _, _):
            show(filter)
            listFocusRequests += 1
        case .showAll:
            showSearchResults()
        }
    }

    /// ⌘Return: all matches, nothing opened.
    func showSearchResults() {
        let text = searchText.trimmingCharacters(in: .whitespaces)
        guard !SearchQuery(text).isEmpty else { return }
        leavingEditor { [self] in
            rememberSearch(text)
            apply(Place(filter: .search(text)))
            listFocusRequests += 1
        }
    }

    private func rememberFound(_ id: String) {
        recentlyFoundIDs = Array(([id] + recentlyFoundIDs.filter { $0 != id }).prefix(10))
        saveRecents()
    }

    private func rememberSearch(_ text: String) {
        guard !SearchQuery(text).isEmpty else { return }
        recentSearches = Array(([text] + recentSearches.filter { $0.caseInsensitiveCompare(text) != .orderedSame }).prefix(10))
        saveRecents()
    }

    func clearRecents() {
        recentlyFoundIDs = []
        recentSearches = []
        saveRecents()
    }

    private func saveRecents() {
        guard placeRestored else { return }
        let (items, searches) = (recentlyFoundIDs, recentSearches)
        savedState.save("recents", in: appState.core.uiState) {
            try await $0.set(items, for: .recentItems)
            try await $0.set(searches, for: .recentSearches)
        }
    }

    /// Esc: closes the panel, then clears the text (and leaves the results). False
    /// when there is nothing left to undo.
    func cancelSearch() -> Bool {
        if searchPanelShown, !searchRows.isEmpty {
            searchPanelShown = false
            return true
        }
        guard !searchText.isEmpty else { return false }
        clearSearch()
        return true
    }

    func clearSearch() {
        if isSearchResults {
            leavingEditor { [self] in leaveSearch() }
        } else {
            searchText = ""
        }
        searchPanelShown = false
    }

    /// Back to the list, and the item, the search started from.
    private func leaveSearch() {
        apply(existing(backPlaces.last { if case .search = $0.filter { false } else { true } } ?? Place()))
    }
}
