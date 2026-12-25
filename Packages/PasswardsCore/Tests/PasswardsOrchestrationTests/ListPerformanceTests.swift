import Foundation
import Testing
import PasswardsCore
@testable import PasswardsOrchestration

@Suite struct ListScopeTests {
    private func item(_ id: String, archived: Bool = false, trashed: Bool = false) -> ItemSummary {
        ItemSummary(id: id, vaultID: "v", overview: ItemOverview(title: id, isArchived: archived),
                    createdAt: .distantPast, updatedAt: .distantPast, trashedAt: trashed ? .distantPast : nil)
    }

    @Test func aFixedListShowsItsItemsWhereverTheyAre() {
        let all = [item("a"), item("b", archived: true), item("c", trashed: true), item("d")]
        let shown = VaultQuery.filteredSorted(
            all, filter: .items(["a", "b", "c"]), search: "", categoryFilter: nil, sortKey: .title, ascending: true)
        #expect(shown.map(\.id) == ["a", "b", "c"])
    }

    @Test func watchtowerReportForSomeItems() {
        var report = WatchtowerReport()
        report.generatedAt = Date()
        report.flagged = [.reusedPasswords: ["a", "b"], .weakPasswords: ["b"]]
        report.strengths = [.excellent: ["a", "c"], .terrible: ["b"]]
        report.reusedGroups = [["a", "b"]]

        let some = report.limited(to: ["a", "c"])
        #expect(some.flagged == [.reusedPasswords: ["a"]])
        #expect(some.passwordCount == 2 && some.reusedGroups == [["a", "b"]])
        #expect(some.score == 700) // one reused (0.4), one fine (1.0)
        #expect(report.limited(to: ["c"]).isAllClear)
        #expect(report.limited(to: []).score == nil)
    }

    @Test func lettersForAMissingIcon() {
        #expect(Monogram("GitHub")?.letters == "G")
        #expect(Monogram("Reused One")?.letters == "RO")
        #expect(Monogram("  (router) 2 ")?.letters == "R")
        #expect(Monogram("1Password work")?.letters == "1")
        #expect(Monogram("éclair – shop")?.letters == "ÉS")
        #expect(Monogram(domain: "example.com")?.letters == "E")
        #expect(Monogram(domain: "my-bank.co.uk")?.letters == "MB")
        #expect(Monogram(domain: "") == nil)
        #expect(Monogram(" – ") == nil && Monogram("") == nil)
        #expect(Monogram("a")?.number == Monogram("a")?.number && Monogram("a")?.number != Monogram("b")?.number)
    }

    @Test func markingFoundWords() {
        func marked(_ query: String, _ text: String) -> [String] {
            SearchQuery(query).matches(in: text).map { String(text[$0]) }
        }
        #expect(marked("cafe =favorite", "Café Central, CAFE") == ["Café", "CAFE"])
        #expect(marked("ex com", "me@example.com") == ["ex", "com"])
        #expect(marked("=vault:Work", "Work").isEmpty)
        #expect(marked("x", "").isEmpty)
    }
}

/// A vault of 2,000 items has to stay smooth. The limits are far above what it takes
/// (see the printed times), so a busy machine doesn't fail them.
@Suite(.serialized) struct ListPerformanceTests {
    private static let count = 2000
    private static let words = ["Bank", "Garden", "Élan", "cloud", "Router", "Travel", "Shop", "work", "News", "Zoo", "42"]

    private static let items: [VaultItem] = (0..<count).map { n in
        VaultItem(
            vaultID: "v\(n % 4)",
            overview: ItemOverview(
                title: "\(words[n * 7 % words.count]) \(words[n % words.count]) \(n)", subtitle: "person\(n)@example.com",
                urls: ["https://site\(n).example.com/login"], tags: n % 3 == 0 ? ["Work/Client \(n % 40)"] : [], category: .login),
            details: ItemDetails(sections: [ItemSection(title: "Login", fields: (0..<8).map {
                ItemField(label: "field \($0)", kind: $0 == 1 ? .concealed : .text, value: "value \(n) \($0) lorem ipsum")
            })], notes: String(repeating: "Some notes about item \(n). ", count: 8)),
            updatedAt: Date(timeIntervalSince1970: Double(n * 7919 % 100_000_000)))
    }
    private static let summaries = items.map {
        ItemSummary(id: $0.id, vaultID: $0.vaultID, overview: $0.overview, createdAt: $0.createdAt, updatedAt: $0.updatedAt, trashedAt: nil)
    }

    private func time(_ name: String, limit: Double = 5, _ work: () -> Void) {
        let taken = ContinuousClock().measure(work)
        let seconds = Double(taken.components.seconds) + Double(taken.components.attoseconds) / 1e18
        print("2,000 items, \(name): \((seconds * 1000).formatted(.number.precision(.fractionLength(1)))) ms")
        #expect(seconds < limit, "\(name) took \(seconds) s")
    }

    @Test func buildingAndSearchingLists() {
        let (items, summaries) = (Self.items, Self.summaries)
        func list(_ key: VaultSortKey, _ filter: VaultFilter = .allItems) -> [ItemSummary] {
            VaultQuery.filteredSorted(summaries, filter: filter, search: "", categoryFilter: nil, sortKey: key, ascending: true)
        }
        var visible: [ItemSummary] = []
        time("list by title") { visible = list(.title) }
        #expect(visible.count == Self.count)
        time("letters") { _ = VaultQuery.groupedByLetter(visible) }
        time("list by date") { visible = list(.dateEdited) }
        time("months") { _ = VaultQuery.grouped(visible, sortKey: .dateEdited) }
        time("tag list") { visible = list(.dateEdited, .tag("Work")) }
        #expect(visible.count == 667)
        time("sidebar tags") { _ = TagTree.build(Set(summaries.flatMap(\.overview.tags))) }

        var index = SearchIndex()
        var details: SearchIndex.Details?
        time("index overviews") { index.update(summaries) }
        time("prepare details") { details = .init(of: items) }
        time("add details") { index.add(details!) }
        time("reload unchanged") { index.update(summaries) }
        #expect(index.staleIDs.isEmpty)
        for text in ["g", "gar", "garden 1999", "ipsum", "nothing like it"] {
            time("search “\(text)”") { _ = index.search(SearchQuery(text), vaultNames: [:]) }
        }
        #expect(index.search(SearchQuery("ipsum"), vaultNames: [:]).count == Self.count)
        time("find in list") { _ = summaries.filter { index.contains(SearchQuery("lorem 7"), itemID: $0.id) } }
    }
}
