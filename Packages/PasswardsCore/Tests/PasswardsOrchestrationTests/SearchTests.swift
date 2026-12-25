import Foundation
import Testing
import PasswardsCore
@testable import PasswardsOrchestration

@Suite struct SearchQueryTests {
    @Test func wordsPhrasesAndFilters() {
        let query = SearchQuery("Café \"two words.\" =favorite =vault:\"My Work\" =tag:Home/Kids =untagged =category:Login")
        #expect(query.terms == ["cafe", "two words."])
        #expect(query.filters == [.favorite, .vault("My Work"), .tag("Home/Kids"), .untagged, .category("Login")])
    }

    @Test func halfTypedInputIsHarmless() {
        #expect(SearchQuery("=fav").isEmpty)
        #expect(SearchQuery("=vault:").isEmpty)
        #expect(SearchQuery("\"open phrase").terms == ["open phrase"])
        #expect(SearchQuery("=vault:\"My Wo").filters == [.vault("My Wo")])
        #expect(SearchQuery("  ").isEmpty)
        #expect(SearchQuery("27\"").terms == ["27\""])
        #expect(SearchQuery("=5").terms == ["=5"])
    }

    @Test func filterTextReadsBack() {
        for filter in [SearchQuery.Filter.vault("My Work"), .tag("a/b c"), .category("Secure Note"), .favorite, .untagged] {
            #expect(SearchQuery(SearchQuery.text(for: filter)).filters == [filter])
        }
    }

    @Test func suggestsFiltersAndTheirValues() {
        func suggest(_ text: String) -> [SearchQuery.Suggestion] {
            SearchQuery.suggestions(for: text, tags: ["Travel", "Work"], categories: ["Login"], vaults: ["My Work", "Personal"])
        }
        #expect(suggest("=").map(\.title) == SearchQuery.filterNames)
        #expect(suggest("bank =fa").map(\.completed) == ["bank =favorite "])
        #expect(suggest("=ta").map(\.completed) == ["=tag:"])
        #expect(suggest("=vault:").map(\.title) == ["=vault:My Work", "=vault:Personal"])
        #expect(suggest("x =vault:my").map(\.completed) == ["x =vault:\"My Work\" "])
        #expect(SearchQuery.suggestions(for: "=vault:", tags: [], categories: [], vaults: ["Home", "Home"]).count == 1)
        #expect(suggest("bank").isEmpty && suggest("=favorite ").isEmpty && suggest("=favorite").isEmpty)
    }
}

@Suite struct SearchIndexTests {
    private let vaults = ["v1": "Personal", "v2": "Work", "v3": "Workshop"]

    private func item(
        _ id: String, _ title: String, subtitle: String = "", vault: String = "v1", tags: [String] = [],
        urls: [String] = [], favorite: Bool = false, archived: Bool = false, trashed: Bool = false,
        category: PasswardsCore.Category = .login, sections: [ItemSection] = [], notes: String = "",
        history: [PasswordHistoryEntry] = []
    ) -> VaultItem {
        VaultItem(
            id: id, vaultID: vault,
            overview: ItemOverview(title: title, subtitle: subtitle, urls: urls, tags: tags,
                                   isFavorite: favorite, isArchived: archived, category: category),
            details: ItemDetails(sections: sections, notes: notes, passwordHistory: history),
            createdAt: .distantPast, updatedAt: Date(timeIntervalSince1970: 1),
            trashedAt: trashed ? .distantPast : nil
        )
    }

    private func summary(_ item: VaultItem) -> ItemSummary {
        ItemSummary(id: item.id, vaultID: item.vaultID, overview: item.overview,
                    createdAt: item.createdAt, updatedAt: item.updatedAt, trashedAt: item.trashedAt)
    }

    private func index(_ items: [VaultItem]) -> SearchIndex {
        var index = SearchIndex()
        index.update(items.map(summary))
        index.setDetails(of: items)
        return index
    }

    private func ids(_ text: String, _ items: [VaultItem]) -> [String] {
        index(items).search(SearchQuery(text), vaultNames: vaults).map(\.id)
    }

    @Test func bestMatchFirst() {
        let items = [
            item("note", "Zebra", notes: "about the bank"),
            item("tag", "Yak", tags: ["bank"]),
            item("inside", "Riverbank"),
            item("word", "My Bank"),
            item("start", "Bankside"),
            item("exact", "bank"),
            item("subtitle", "Xerox", subtitle: "bank@example.com"),
        ]
        #expect(ids("bank", items) == ["exact", "start", "word", "inside", "subtitle", "tag", "note"])
    }

    @Test func favoritesWinATieThenTheAlphabet() {
        #expect(ids("a", [item("1", "Ab"), item("2", "Ac", favorite: true), item("3", "Aa")]) == ["2", "3", "1"])
    }

    @Test func everyWordHasToMatchButAPhraseStaysTogether() {
        let items = [item("1", "Home Wi-Fi", notes: "router in the attic"), item("2", "Attic key"), item("3", "Fi home wi")]
        #expect(ids("attic home", items) == ["1"])
        #expect(ids("\"home wi-fi\"", items) == ["1"])
        #expect(ids("home", items) == ["1", "3"])
    }

    @Test func archivedAndDeletedItemsStayOut() {
        #expect(ids("x", [item("1", "x"), item("2", "x", archived: true), item("3", "x", trashed: true)]) == ["1"])
    }

    @Test func filtersNarrowAndCombine() {
        let items = [
            item("1", "One", vault: "v2", tags: ["Home/Kids"], favorite: true),
            item("2", "Two", vault: "v3", category: .secureNote),
            item("3", "Three", vault: "v1", tags: ["home"]),
        ]
        #expect(ids("=vault:Work", items) == ["1"]) // not Workshop
        #expect(Set(ids("=vault:wor", items)) == ["1", "2"])
        #expect(Set(ids("=tag:home", items)) == ["1", "3"])
        #expect(ids("=untagged", items) == ["2"])
        #expect(ids("=category:secure", items) == ["2"])
        #expect(ids("=tag:home =favorite", items) == ["1"])
        #expect(ids("=tag:home three", items) == ["3"])
        #expect(ids("=vault:nowhere", items).isEmpty)
    }

    /// ⌘F in a tag or vault fills in its name without the quotes.
    @Test func namesWithQuotesCanBeFiltered() {
        let index = index([item("1", "One", vault: "q", tags: ["27\" screen"]), item("2", "Two")])
        for filter in [SearchQuery.Filter.tag("27\" screen"), .vault("My \"best\" one")] {
            let hits = index.search(SearchQuery(SearchQuery.text(for: filter)), vaultNames: ["q": "My \"best\" one", "v1": "Personal"])
            #expect(hits.map(\.id) == ["1"])
        }
    }

    /// Emoji and letters made of several code points once compared differently.
    @Test func oddCharactersAreHarmless() {
        let items = ["👍🏽 x", "कि", "👨‍👩‍👧 family", "🇫🇷 France", "e\u{301}clair", ""].enumerated().map { item("\($0)", $1) }
        for text in ["👍", "क", "👨", "🇫", "\u{1F3FD}", "\u{301}", "👩", "é"] { _ = ids(text, items) }
        #expect(ids("eclair", items) == ["4"])
    }

    @Test func saysWhyItMatched() throws {
        let long = String(repeating: "filler words ", count: 20) + "the spare key is under the mat"
        let items = [item("1", "House", subtitle: "sub", sections: [
            ItemSection(title: "Garden shed", fields: [ItemField(label: "network name", kind: .text, value: "Attic5G")]),
        ], notes: "first line\n" + long)]
        func detail(_ text: String) -> String? { index(items).search(SearchQuery(text), vaultNames: vaults).first?.detail }
        #expect(detail("house") == "sub")
        #expect(detail("attic") == "network name: Attic5G")
        #expect(detail("garden") == "section: Garden shed")
        let excerpt = try #require(detail("spare"))
        #expect(excerpt.hasPrefix("notes: …") && excerpt.contains("spare key") && !excerpt.contains("first line"))
    }

    /// The index lives in plain memory, so nothing secret may ever be in it.
    @Test func secretsAreNeverIndexed() {
        let secrets: [(ItemField, String)] = [
            (ItemField(label: "one", kind: .concealed, value: "topsecret1"), "topsecret1"),
            (ItemField(label: "two", kind: .otp, value: "topsecret2"), "topsecret2"),
            (ItemField(label: "three", kind: .sshKey, value: "topsecret3"), "topsecret3"),
            (ItemField(label: "four", kind: .text, value: "topsecret4", purpose: .password), "topsecret4"),
            (ItemField(label: "five", kind: .unknown("passkey"), value: "topsecret5"), "topsecret5"),
            (ItemField(label: "six", kind: .file, value: "topsecret6"), "topsecret6"),
            (ItemField(label: "seven", kind: .linkedItem, value: "topsecret7"), "topsecret7"),
        ]
        let holder = item("1", "Plain", sections: [ItemSection(title: "s", fields: secrets.map(\.0))],
                          notes: "just notes", history: [PasswordHistoryEntry(value: "topsecret8", replacedAt: .distantPast)])
        let index = index([holder])
        #expect(index.search(SearchQuery("topsecret"), vaultNames: vaults).isEmpty)
        #expect(!index.contains(SearchQuery("topsecret"), itemID: "1"))
        #expect(!String(reflecting: index).contains("topsecret"))
        #expect(index.search(SearchQuery("just"), vaultNames: vaults).first?.detail == "notes: just notes")
    }

    /// Every field a real item can start with: found if it's shown, not if it's masked.
    @Test func noTemplateLeaksASecret() {
        for category in PasswardsCore.Category.allCases {
            var sections = CategoryTemplates.template(for: category)
            var secret: [String] = []
            var plain: [String] = []
            for s in sections.indices {
                for f in sections[s].fields.indices {
                    let value = "zq\(s)x\(f)zq"
                    sections[s].fields[f].value = value
                    let field = sections[s].fields[f]
                    if field.kind.isSecret || field.purpose == .password {
                        secret.append(value)
                    } else if field.kind != .file && field.kind != .linkedItem {
                        plain.append(value)
                    }
                }
            }
            let index = index([item("1", "Plain", category: category, sections: sections)])
            for value in secret {
                #expect(!index.contains(SearchQuery(value), itemID: "1"), "\(category.rawValue)")
                #expect(!String(reflecting: index).contains(value), "\(category.rawValue)")
            }
            for value in plain { #expect(index.contains(SearchQuery(value), itemID: "1"), "\(category.rawValue)") }
        }
    }

    @Test func followsChangesAndKnowsWhatIsStale() {
        var changed = item("1", "House", notes: "old words")
        var index = index([changed, item("2", "Other")])
        #expect(index.staleIDs.isEmpty)
        changed.details.notes = "new words"
        changed.updatedAt = Date(timeIntervalSince1970: 2)
        index.update([summary(changed)])
        #expect(index.staleIDs == ["1"])
        #expect(index.search(SearchQuery("other"), vaultNames: vaults).isEmpty)
        index.setDetails(of: [changed])
        #expect(index.staleIDs.isEmpty)
        #expect(index.search(SearchQuery("old"), vaultNames: vaults).isEmpty)
        #expect(index.search(SearchQuery("new"), vaultNames: vaults).map(\.id) == ["1"])
    }

    @Test func groupsByLetter() {
        let titles = ["", "1Up", "€uro", "Ad", "Æb", "Ａf", "Árbol", "bee", "Œb", "Щ"]
        let groups = VaultQuery.groupedByLetter(titles.map { summary(item($0, $0)) })
        #expect(groups.map(\.header) == ["#", "A", "B", "O", "Щ"])
        #expect(groups.map(\.items.count) == [3, 4, 1, 1, 1])
    }

    @Test func locationsAreFoundAndFiltered() {
        var alarm = item("1", "Alarm"), blank = item("2", "Blank")
        alarm.details.location = ItemLocation(label: "Cabin", address: "1 Lake Road")
        blank.details.location = nil
        #expect(ids("lake road", [alarm, blank]) == ["1"])
        #expect(ids("=location", [alarm, blank]) == ["1"])
        #expect(ids("=location blank", [alarm, blank]).isEmpty)
        #expect(index([alarm]).search(SearchQuery("cabin"), vaultNames: vaults).first?.detail == "location: Cabin")
        #expect(SearchQuery(SearchQuery.text(for: .location)).filters == [.location])
    }

    @Test("Results stay in order after a rename, an addition and a removal")
    func orderFollowsChanges() {
        var items = [item("1", "éb x"), item("2", "Ea x"), item("3", "ec x")]
        var index = index(items)
        func order() -> [String] { index.search(SearchQuery("x"), vaultNames: vaults).map(\.id) }
        #expect(order() == ["2", "1", "3"])
        items[1].overview.title = "Zz x"
        index.update(items.map(summary))
        #expect(order() == ["1", "3", "2"])
        items.append(item("0", "ZZ x"))
        index.update(items.map(summary))
        #expect(order() == ["1", "3", "0", "2"])
        items.removeFirst()
        index.update(items.map(summary))
        #expect(order() == ["3", "0", "2"])
    }
}
