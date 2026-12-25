import Foundation
import Testing
import PasswardsCore
@testable import PasswardsOrchestration

@Suite struct ListSelectionTests {
    private let order = ["a", "b", "c", "d", "e"]

    @Test func commandClickTogglesAndShiftClickSelectsBetween() {
        var selection = ListSelection()
        selection.select("b", in: order)
        #expect(selection.single == "b")
        selection.toggle("d", in: order)
        #expect(selection.ids == ["b", "d"] && selection.single == nil)
        selection.toggle("b", in: order)
        #expect(selection.single == "d")
        selection.select("b", in: order)
        selection.extend(to: "d", in: order)
        #expect(selection.ids == ["b", "c", "d"])
        // The anchor stays, so a second Shift-click measures from the same row.
        selection.extend(to: "a", in: order)
        #expect(selection.ids == ["a", "b"])
    }

    @Test func shiftClickWithoutAnAnchorSelectsOneRow() {
        var selection = ListSelection()
        selection.extend(to: "c", in: order)
        #expect(selection.single == "c")
    }

    @Test func arrowKeysMoveExtendAndStopAtTheEnds() {
        var selection = ListSelection()
        #expect(selection.move(by: 1, in: order) == "a")
        #expect(selection.move(by: -1, in: order) == "a")
        #expect(selection.move(by: 1, extending: true, in: order) == "b")
        #expect(selection.move(by: 1, extending: true, in: order) == "c")
        #expect(selection.ids == ["a", "b", "c"])
        #expect(selection.move(by: -1, extending: true, in: order) == "b")
        #expect(selection.ids == ["a", "b"])
        #expect(selection.move(by: 1, in: []) == nil)
    }

    @Test func arrowKeysCarryOnWhereADeletedRowWas() {
        var selection = ListSelection()
        selection.select("c", in: order)
        selection.deselect()
        #expect(selection.ids.isEmpty)
        #expect(selection.move(by: 1, in: ["a", "b", "d", "e"]) == "d")
        selection.select("c", in: order)
        selection.deselect()
        #expect(selection.move(by: -1, in: ["a", "b", "d", "e"]) == "b")
    }

    @Test func selectAllAndPrune() {
        var selection = ListSelection("b")
        selection.selectAll(order)
        #expect(selection.ids.count == 5)
        selection.prune(to: ["a", "e"])
        #expect(selection.ids == ["a", "e"])
    }
}

@Suite struct PrimaryFieldTests {
    private func primary(_ category: PasswardsCore.Category, notes: String = "", _ fields: [ItemField]) -> String? {
        VaultQuery.primaryField(of: VaultItem(
            vaultID: "v", overview: ItemOverview(category: category),
            details: ItemDetails(sections: [ItemSection(title: "", fields: fields)], notes: notes)))?.value
    }
    private let user = ItemField(label: "username", kind: .text, value: "me", purpose: .username)
    private let secret = ItemField(label: "password", kind: .concealed, value: "secret", purpose: .password)

    /// ⌘C says "Copy Username", so it must not copy a password instead.
    @Test func aLoginGivesItsUsernameOrNothing() {
        #expect(primary(.login, [secret, user]) == "me")
        #expect(primary(.login, notes: "note", [secret]) == nil)
    }

    @Test func otherItemsGiveTheirMainField() {
        #expect(primary(.creditCard, [user, secret]) == "secret") // the number, not the name on it
        #expect(primary(.password, [secret]) == "secret")
        #expect(primary(.document, [ItemField(label: "file", kind: .file, value: "id"), ItemField(label: "x", kind: .text, value: "text")]) == "text")
        #expect(primary(.secureNote, notes: "note", []) == "note")
        #expect(primary(.secureNote, []) == nil)
    }
}

@Suite struct TagTreeTests {
    @Test func nestsAtSlashesAndCreatesMissingParents() {
        let tree = TagTree.build(["Work/Clients/Acme", "work", "Travel", "apps"])
        #expect(tree.map(\.name) == ["apps", "Travel", "work", "Work"])
        let work = tree.last!
        #expect(work.flattened().map(\.path) == ["Work", "Work/Clients", "Work/Clients/Acme"])
        #expect(work.flattened().map(\.name) == ["Work", "Clients", "Acme"])
        #expect(work.flattened().map(\.depth) == [0, 1, 2])
        #expect(work.flattened(folded: ["Work/Clients"]).map(\.path) == ["Work", "Work/Clients"])
    }

    @Test func oddSlashesDontBreakTheTree() {
        #expect(TagTree.build(["/a", "b/", "c//d", ""]).flatMap { $0.flattened().map(\.path) } == ["/a", "b", "b/", "c", "c//d"])
    }
}

@Suite struct TagPathTests {
    @Test func renamingMovesNestedTagsAndMerges() {
        #expect(TagPath.renaming("Work", to: "Job", in: ["Work/A", "Work", "Workshop"]) == ["Job/A", "Job", "Workshop"])
        #expect(TagPath.renaming("Work", to: "Job", in: ["Job", "Work"]) == ["Job"])
        #expect(TagPath.renaming("Work", to: "Job", in: ["Workshop"]) == ["Workshop"])
    }

    @Test func typedNamesAreTidied() {
        #expect(TagPath.normalized(" Work / Clients/ ") == "Work/Clients")
        #expect(TagPath.normalized(" / ") == "")
    }
}

@Suite struct ColumnLayoutTests {
    @Test func keepsTheChosenWidthsWhenThereIsRoom() {
        let layout = ColumnLayout(window: 1278, sidebar: 257, list: 301)
        #expect(layout.sidebar == 257 && layout.list == 301 && !layout.isNarrow)
    }

    @Test(arguments: [700.0, 850, 900, 1000, 1180])
    func theItemPageKeepsItsWidth(window: Double) {
        let layout = ColumnLayout(window: window, sidebar: 340, list: 460)
        let taken = layout.list + (layout.isNarrow ? 0 : layout.sidebar)
        #expect(window - taken >= ColumnLayout.detailMinimum)
        #expect(layout.list >= 260 && layout.sidebar >= 210)
    }

    @Test func narrowWindowsAndZoomFoldTheSidebar() {
        #expect(ColumnLayout(window: 800, sidebar: 257, list: 301).isNarrow)
        #expect(!ColumnLayout(window: 900, sidebar: 257, list: 301).isNarrow)
        #expect(ColumnLayout(window: 1200, sidebar: 257, list: 301, zoom: 1.5).isNarrow)
    }
}

@Suite struct WebAddressTests {
    @Test func onlyARealSchemeCounts() {
        #expect(WebAddress.url("httpbin.org")?.absoluteString == "https://httpbin.org")
        #expect(WebAddress.url("https.example.com")?.host() == "https.example.com")
        #expect(WebAddress.url(" HTTP://example.com ")?.host() == "example.com")
        #expect(WebAddress.url("file:///etc/passwd") == nil)
        #expect(WebAddress.url("") == nil)
    }
}
