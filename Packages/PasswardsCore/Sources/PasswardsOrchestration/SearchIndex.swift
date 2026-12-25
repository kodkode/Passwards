import Foundation
import PasswardsCore

/// An item that matches a search, best first.
public struct SearchHit: Identifiable, Equatable, Sendable {
    public let summary: ItemSummary
    /// Why it matched, e.g. "Wi-Fi name: Attic". The subtitle when the title did.
    public let detail: String
    public var id: String { summary.id }

    public init(summary: ItemSummary, detail: String) {
        self.summary = summary
        self.detail = detail
    }
}

/// The searchable text of every item, built after unlock and kept in memory only.
///
/// Passwords and other secrets never go in: fields that are secret when copied,
/// attachments, linked items and old passwords are all left out, so they can't be
/// found, shown in a result, or left behind.
public struct SearchIndex: Sendable {
    /// One piece of text an item can be found by.
    fileprivate struct Text: Sendable {
        let label: String
        let value: String
        let folded: String

        init(label: String = "", _ value: String) {
            self.label = label
            self.value = value
            folded = SearchQuery.fold(value)
        }
    }

    private struct Entry: Sendable {
        var summary: ItemSummary
        var title: Text
        var overview: [Text]
        var details: [Text] = []
        var hasLocation = false
        /// Its place in the order of titles. The same for equal ones.
        var order = 0
        /// The version of the item `details` came from.
        var detailsVersion: Date?
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }

    // MARK: Building

    /// Takes over the current items. Details stay as they were until `setDetails`.
    public mutating func update(_ summaries: [ItemSummary]) {
        var next: [String: Entry] = [:]
        next.reserveCapacity(summaries.count)
        for summary in summaries {
            if var entry = entries[summary.id], entry.summary.overview == summary.overview {
                entry.summary = summary
                next[summary.id] = entry
            } else {
                let overview = summary.overview
                let old = entries[summary.id]
                next[summary.id] = Entry(
                    summary: summary,
                    title: Text(overview.title),
                    overview: [Text(overview.subtitle)] + overview.allWebsites.map { Text(label: "website", $0) }
                        + overview.tags.map { Text(label: "tag", $0) },
                    details: old?.details ?? [], hasLocation: old?.hasLocation ?? false, order: old?.order ?? 0,
                    detailsVersion: old?.detailsVersion
                )
            }
        }
        // Worked out here, because comparing titles for every key typed is slow.
        if next.count != entries.count || next.contains(where: { entries[$0.key]?.title.value != $0.value.title.value }) {
            let sorted = next.values.map { ($0.summary.id, $0.title.value) }.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
            var order = 0
            for (index, (id, title)) in sorted.enumerated() {
                if index > 0, sorted[index - 1].1.localizedCaseInsensitiveCompare(title) != .orderedSame { order += 1 }
                next[id]?.order = order
            }
        }
        entries = next
    }

    /// Items whose details are missing or older than the item.
    public var staleIDs: [String] {
        entries.values.filter { $0.detailsVersion != $0.summary.updatedAt }.map(\.summary.id)
    }

    /// The searchable part of some items' details. Preparing it is the slow part of
    /// indexing, so it can be done off the main thread and added afterwards.
    public struct Details: Sendable {
        fileprivate var texts: [String: (version: Date, texts: [Text], hasLocation: Bool)]

        public init(of items: [VaultItem]) {
            texts = Dictionary(items.map { ($0.id, ($0.updatedAt, SearchIndex.searchableText($0.details), $0.details.location != nil)) }, uniquingKeysWith: { $1 })
        }
    }

    public mutating func add(_ details: Details) {
        for (id, new) in details.texts where entries[id] != nil {
            entries[id]?.details = new.texts
            entries[id]?.hasLocation = new.hasLocation
            entries[id]?.detailsVersion = new.version
        }
    }

    public mutating func setDetails(of items: [VaultItem]) { add(Details(of: items)) }

    private static func searchableText(_ details: ItemDetails) -> [Text] {
        var texts: [Text] = []
        for section in details.sections {
            if !section.title.isEmpty { texts.append(Text(label: "section", section.title)) }
            for field in section.fields where !field.value.isEmpty && !field.isSecretWhenCopied {
                switch field.kind {
                case .file, .linkedItem: break // the value is an ID
                default:
                    texts.append(Text(label: field.label, field.value))
                    texts.append(Text(label: "field", field.label))
                }
            }
        }
        for text in [details.location?.label, details.location?.address].compactMap(\.self) where !text.isEmpty {
            texts.append(Text(label: "location", text))
        }
        if !details.notes.isEmpty { texts.append(Text(label: "notes", details.notes)) }
        return texts
    }

    // MARK: Searching

    /// Active items matching `query`, best match first. Archived and deleted items
    /// are left out.
    public func search(_ query: SearchQuery, vaultNames: [String: String]) -> [SearchHit] {
        guard !query.isEmpty else { return [] }
        let accepts = Self.acceptance(query.filters, vaultNames: vaultNames)
        let onlyLocations = query.filters.contains(.location)
        var ranked: [(rank: Int, order: Int, hit: SearchHit)] = []
        for entry in entries.values where entry.summary.trashedAt == nil && !entry.summary.overview.isArchived && accepts(entry.summary) {
            if onlyLocations, !entry.hasLocation { continue }
            guard let match = Self.match(entry, terms: query.terms) else { continue }
            ranked.append((match.rank, entry.order, SearchHit(summary: entry.summary, detail: match.detail)))
        }
        return ranked.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            let (x, y) = (a.hit.summary, b.hit.summary)
            if x.overview.isFavorite != y.overview.isFavorite { return x.overview.isFavorite }
            return a.order == b.order ? x.id < y.id : a.order < b.order
        }.map(\.hit)
    }

    /// For "find in this list": whether every word occurs somewhere in the item.
    public func contains(_ query: SearchQuery, itemID: String) -> Bool {
        guard let entry = entries[itemID] else { return false }
        return Self.match(entry, terms: query.terms) != nil
    }

    /// Lower ranks are better matches. The detail explains the least obvious word.
    private static func match(_ entry: Entry, terms: [String]) -> (rank: Int, detail: String)? {
        var rank = 0
        var worst = 0
        var detail = entry.summary.overview.subtitle
        for term in terms {
            guard let found = place(of: term, in: entry) else { return nil }
            rank += found.rank
            if found.rank > max(worst, 4), let text = found.text {
                worst = found.rank
                detail = (text.label.isEmpty ? "" : text.label + ": ") + excerpt(text, around: term)
            }
        }
        return (rank, detail)
    }

    private static func place(of term: String, in entry: Entry) -> (rank: Int, text: Text?)? {
        let title = entry.title.folded
        if title == term { return (0, nil) }
        if title.hasPrefix(term) { return (1, nil) }
        if let range = title.range(of: term), range.lowerBound > title.startIndex {
            return (title[title.index(before: range.lowerBound)].isLetter ? 3 : 2, nil)
        }
        if entry.overview.first?.folded.contains(term) == true { return (4, nil) }
        if let text = entry.overview.dropFirst().first(where: { $0.folded.contains(term) }) { return (5, text) }
        if let text = entry.details.first(where: { $0.folded.contains(term) }) { return (6, text) }
        return entry.summary.id.caseInsensitiveCompare(term) == .orderedSame ? (0, nil) : nil
    }

    /// One line of the text around the match.
    private static func excerpt(_ text: Text, around term: String) -> String {
        let line = text.value.split(whereSeparator: \.isNewline).first { SearchQuery.fold(String($0)).contains(term) }
            .map(String.init) ?? text.value.replacingOccurrences(of: "\n", with: " ")
        guard line.count > 90,
              let range = line.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]),
              line.distance(from: line.startIndex, to: range.lowerBound) > 30 else {
            return String(line.prefix(140))
        }
        let start = line.index(range.lowerBound, offsetBy: -24)
        return "…" + line[start...].prefix(140)
    }

    /// Vault, tag and category names match exactly if one has that name, otherwise
    /// by their beginning, so results already narrow while the name is typed.
    private static func acceptance(_ filters: [SearchQuery.Filter], vaultNames: [String: String]) -> (ItemSummary) -> Bool {
        let checks: [(ItemSummary) -> Bool] = filters.map { filter in
            switch filter {
            case .untagged: return { $0.overview.tags.isEmpty }
            case .favorite: return { $0.overview.isFavorite }
            case .location: return { _ in true } // in the details, see `search`
            case .tag(let name):
                let wanted = comparable(name)
                return { $0.overview.tags.contains { TagPath.contains(wanted, comparable($0)) } }
            case .category(let name):
                let named = matching(name, Category.allCases.map { ($0.rawValue, $0.displayName) })
                return { named.contains($0.overview.category.rawValue) }
            case .vault(let name):
                let named = matching(name, vaultNames.map { ($0.key, $0.value) })
                return { named.contains($0.vaultID) }
            }
        }
        return { summary in checks.allSatisfy { $0(summary) } }
    }

    private static func matching(_ name: String, _ all: [(id: String, name: String)]) -> Set<String> {
        let wanted = comparable(name)
        let exact = all.filter { comparable($0.name) == wanted }
        return Set((exact.isEmpty ? all.filter { comparable($0.name).hasPrefix(wanted) } : exact).map(\.id))
    }

    /// Filters can't contain a quote (see `SearchQuery.text(for:)`), so names are
    /// compared without them.
    private static func comparable(_ name: String) -> String {
        SearchQuery.fold(name).replacingOccurrences(of: "\"", with: "")
    }
}

extension SearchQuery {
    /// Where the words of this search occur in `text`, for marking them in a list.
    public func matches(in text: String) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        return terms.flatMap { term in
            var found: [Range<String.Index>] = []
            var rest = text.startIndex..<text.endIndex
            while let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], range: rest),
                  !range.isEmpty {
                found.append(range)
                rest = range.upperBound..<text.endIndex
            }
            return found
        }
    }
}
