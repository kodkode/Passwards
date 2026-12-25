import Foundation
import Testing
@testable import PasswardsCore

@Suite("Browser logins")
struct BrowserLoginsTests {
    private func summary(_ id: String, title: String = "Site", username: String = "", url: String = "https://example.com",
                         category: PasswardsCore.Category = .login, archived: Bool = false, trashed: Bool = false) -> ItemSummary {
        ItemSummary(id: id, vaultID: "v", overview: ItemOverview(
            title: title, subtitle: username, urls: [url], isArchived: archived, category: category, hasOTP: id == "otp"),
            createdAt: .now, updatedAt: .now, trashedAt: trashed ? .now : nil)
    }

    @Test func addressKeepsHostsThatStartWithHTTP() {
        #expect(BrowserLogins.address("httpbin.org/login") == "https://httpbin.org/login")
        #expect(BrowserLogins.address("http://router.local") == "http://router.local")
        #expect(BrowserLogins.address(" example.com ") == "https://example.com")
    }

    @Test func onlyLoginsForTheSiteAreOffered() {
        let all = [summary("a"), summary("b", url: "https://evil.com"), summary("c", archived: true),
                   summary("d", trashed: true), summary("e", category: .server)]
        #expect(BrowserLogins.logins(in: all, matching: "https://www.example.com/login").map(\.id) == ["a"])
        #expect(BrowserLogins.logins(in: all, matching: "http://example.com").isEmpty)
    }

    @Test func loginsForExactlyThisHostComeFirst() {
        var favorite = summary("fav", title: "Z", url: "https://mail.example.com")
        favorite.overview.isFavorite = true
        let all = [summary("other", title: "A", url: "https://shop.example.com"), favorite,
                   summary("exact", title: "M", url: "https://new.example.com/login"), summary("bare", title: "B", url: "example.com")]
        #expect(BrowserLogins.logins(in: all, matching: "https://new.example.com/x").map(\.id) == ["exact", "fav", "other", "bare"])
        #expect(BrowserLogins.logins(in: all, matching: "https://www.example.com").map(\.id) == ["bare", "fav", "other", "exact"])
    }

    @Test func listsForPagesCarryNoDetails() {
        let match = BrowserLogins.match(summary("otp", username: "me"))
        #expect(match == .init(itemID: "otp", title: "Site", username: "me", hasCode: true))
    }

    @Test func popupListComesInPages() {
        let all = (0..<600).map { summary("\($0)", title: String(format: "%04d", 599 - $0)) }
        var offset: Int? = 0
        var titles: [String] = []
        while let start = offset {
            let page = BrowserLogins.popupPage(of: all, from: start)
            titles += page.matches.map(\.title)
            offset = page.next
        }
        #expect(titles == (0..<600).map { String(format: "%04d", $0) })
        #expect(BrowserLogins.popupPage(of: all, from: 9999).matches.isEmpty)
        let first = BrowserLogins.popupPage(of: all, from: 0).matches[0].itemID
        let warned = BrowserLogins.popupPage(of: all, from: 0, alerts: [first: ["Weak Password"]]).matches
        #expect(warned.compactMap(\.alerts) == [["Weak Password"]])
        #expect(BrowserLogins.popupPage(of: all, from: -1).matches.count == BrowserLogins.pageSize)
    }

    /// Longest allowed values in a two-byte script must still fit one message.
    @Test func fullPopupPageFitsTheMessageLimit() throws {
        let long = String(repeating: "ש", count: 5000)
        let all = (0..<BrowserLogins.pageSize).map { summary("\($0)", title: long, username: long, url: "https://\(long)") }
        let page = BrowserLogins.popupPage(of: all, from: 0)
        let sealed = try JSONEncoder().encode(BrowserResponse(id: 1, matches: page.matches)).base64EncodedString()
        #expect(sealed.utf8.count < NativeMessageFraming.maxFrameLength)
    }

    // MARK: Saving

    @Test func saveTarget() {
        let site = [summary("a", username: "ann"), summary("b", username: "bob")]
        func target(_ request: BrowserRequest) -> BrowserLogins.SaveTarget { BrowserLogins.target(for: request, among: site) }
        #expect(target(.init(id: 1, method: .loginSave, username: "bob")) == .update(itemID: "b"))
        #expect(target(.init(id: 1, method: .loginSave, username: "cat")) == .new)
        #expect(target(.init(id: 1, method: .loginSave, username: "bob", createNew: true)) == .new)
        #expect(target(.init(id: 1, method: .loginSave, itemID: "a", username: "bob")) == .update(itemID: "a"))
        // An item of another site, chosen by a manipulated request.
        #expect(target(.init(id: 1, method: .loginSave, itemID: "bank", username: "bob", createNew: true)) == .notAllowed)
    }

    @Test func missingUsernameMeansTheOnlyLogin() {
        let ann = summary("a", username: "ann"), bob = summary("b", username: "bob")
        #expect(BrowserLogins.existing(username: "", among: [ann])?.id == "a")
        #expect(BrowserLogins.existing(username: "", among: [ann, bob]) == nil)
        #expect(BrowserLogins.existing(username: "cat", among: [ann]) == nil)
    }

    @Test func usernamesDifferingInCaseAreTheSameUnlessBothAreSaved() {
        let upper = summary("A", username: "Me@example.org"), lower = summary("a", username: "me@example.org")
        #expect(BrowserLogins.existing(username: "me@example.org", among: [upper])?.id == "A")
        #expect(BrowserLogins.existing(username: "me@example.org", among: [upper, lower])?.id == "a")
    }

    @Test("Updating a login without a password field adds one instead of losing the password")
    func setPasswordAddsMissingField() {
        let username = ItemField(label: "username", kind: .text, value: "me", purpose: .username)
        let site = ItemField(label: "website", kind: .url, value: "https://example.com")
        var details = ItemDetails(sections: [ItemSection(), ItemSection(fields: [username, site])])
        BrowserLogins.setPassword("new", in: &details)
        #expect(details.sections[1].fields.map(\.label) == ["username", "password", "website"])
        #expect(details.firstField(withPurpose: .password)?.value == "new")
        #expect(details.firstField(withPurpose: .password)?.kind == .concealed)

        BrowserLogins.setPassword("newer", in: &details)
        #expect(details.sections[1].fields.count == 3)
        #expect(details.firstField(withPurpose: .password)?.value == "newer")

        var empty = ItemDetails()
        BrowserLogins.setPassword("x", in: &empty)
        #expect(empty.firstField(withPurpose: .password)?.value == "x")
    }

    @Test func newLoginIsComplete() {
        let item = BrowserLogins.newLogin(
            title: " ", username: "me", password: "pw", url: "https://example.com/login?token=abc#x", vaultID: "work")
        #expect(item.vaultID == "work")
        #expect(item.overview.title == "example.com")
        #expect(item.overview.tags.isEmpty)
        #expect(item.details.firstField(withPurpose: .username)?.value == "me")
        #expect(item.details.firstField(withPurpose: .password)?.value == "pw")
        #expect(item.details.firstField(ofKind: .url)?.value == "https://example.com/login")
        #expect(BrowserLogins.withoutQuery("https://me:pw@example.com:8443/a?b") == "https://example.com:8443/a")
    }

    // MARK: Generator

    @Test func generatorFollowsTheRecipeAndThePageLimit() {
        #expect(BrowserLogins.generate(nil)?.count == 20)
        #expect(BrowserLogins.generate(.init(length: 30, maxLength: 12))?.count == 12)
        #expect(BrowserLogins.generate(.init(maxLength: 6)) == nil)
        #expect(BrowserLogins.generate(.init(kind: "from the future"))?.count == 20)
        #expect(BrowserLogins.generate(.init(kind: "smart"))?.count == 20)
        #expect(BrowserLogins.generate(.init(kind: "smart", maxLength: 12))?.count == 12)
        #expect(BrowserLogins.generate(.init(kind: "smart", maxLength: 6)) == nil)
        let letters = BrowserLogins.generate(.init(kind: "random", length: 40, numbers: false, symbols: false))
        #expect(letters?.allSatisfy(\.isLetter) == true)
        let pin = BrowserLogins.generate(.init(kind: "pin", length: 4))
        #expect(pin?.count == 4 && pin?.allSatisfy(\.isNumber) == true)
        #expect(BrowserLogins.generate(.init(kind: "memorable", length: 5, separator: "periods"))?.split(separator: ".").count == 5)
        #expect((BrowserLogins.generate(.init(kind: "memorable", length: 8, maxLength: 16))?.count ?? 99) == 16)
    }
}

@Suite("Browser pairings")
struct BrowserPairingListTests {
    private let key = Data(repeating: 1, count: 32), secret = Data(repeating: 2, count: 32)

    @Test("Pairings from before names were kept still work")
    func readsTheOldFormat() throws {
        let old = try JSONEncoder().encode([key.base64EncodedString(): secret.base64EncodedString()])
        var list = BrowserPairingList(secrets: old, info: nil)
        #expect(list.secret(forExtensionKey: key) == secret)
        #expect(list.pairings == [BrowserPairing(id: key.base64EncodedString())])
        // An older build reads the secrets blob directly.
        #expect(try JSONDecoder().decode([String: String].self, from: list.secretsBlob) == [key.base64EncodedString(): secret.base64EncodedString()])

        let firstUse = list.noteUse(extensionKey: key, client: "Brave")
        let sameDay = list.noteUse(extensionKey: key, client: "Brave")
        #expect(firstUse && !sameDay)
        #expect(list.pairings.first?.name == "Brave")
        #expect(list.pairings.first?.pairedAt == nil)
    }

    @Test func removeAndReload() throws {
        let other = Data(repeating: 3, count: 32)
        var list = BrowserPairingList(secrets: nil, info: nil)
        list.add(extensionKey: key, secret: secret, client: "Google Chrome", at: Date(timeIntervalSince1970: 1))
        list.add(extensionKey: other, secret: secret, client: nil, at: Date(timeIntervalSince1970: 2))
        #expect(list.pairings.map(\.name) == [nil, "Google Chrome"])
        list.remove(id: key.base64EncodedString())
        let reloaded = BrowserPairingList(secrets: try list.secretsBlob, info: try list.infoBlob)
        #expect(reloaded.secret(forExtensionKey: key) == nil)
        #expect(reloaded.pairings.map(\.id) == [other.base64EncodedString()])
        // A revoked browser can't list itself again.
        let revokedUse = list.noteUse(extensionKey: key, client: "Google Chrome")
        #expect(!revokedUse)
        #expect(list.pairings.count == 1)
    }
}

/// The names `BrowserExtension/background.js` and `popup.js` use on the wire. A
/// renamed Swift property must not go unnoticed: the extension updates separately.
@Suite("Browser wire names")
struct BrowserWireNamesTests {
    private func request(_ json: String) throws -> BrowserRequest {
        try JSONDecoder().decode(BrowserRequest.self, from: Data(json.utf8))
    }

    @Test("Requests as the extension writes them")
    func requests() throws {
        #expect(try request(#"{"id":1,"method":"credentials.query","detail":true,"offset":250}"#)
            == BrowserRequest(id: 1, method: .credentialsQuery, detail: true, offset: 250))
        #expect(try request(#"{"id":2,"method":"code.fill","url":"https://a.com/","itemID":"i"}"#)
            == BrowserRequest(id: 2, method: .codeFill, url: "https://a.com/", itemID: "i"))
        #expect(try request(#"{"id":3,"method":"code.copy","itemID":"i"}"#) == BrowserRequest(id: 3, method: .codeCopy, itemID: "i"))
        #expect(try request(#"{"id":4,"method":"item.icons","itemIDs":["i","j"]}"#)
            == BrowserRequest(id: 4, method: .itemIcons, itemIDs: ["i", "j"]))
        #expect(try request(#"{"id":5,"method":"password.generate","recipe":{"kind":"memorable","length":4,"numbers":true,"symbols":false,"separator":"hyphens","capitalize":true,"maxLength":30}}"#)
            == BrowserRequest(id: 5, method: .generate, recipe: .init(
                kind: "memorable", length: 4, numbers: true, symbols: false, separator: "hyphens", capitalize: true, maxLength: 30)))
        #expect(try request(#"{"id":6,"method":"password.copy","password":"p"}"#) == BrowserRequest(id: 6, method: .generatedCopy, password: "p"))
        #expect(try request(#"{"id":7,"method":"app.open","itemID":"i","action":"edit"}"#)
            == BrowserRequest(id: 7, method: .appOpen, itemID: "i", action: "edit"))
        #expect(try request(#"{"id":8,"method":"app.lock"}"#) == BrowserRequest(id: 8, method: .appLock))
        #expect(try request(#"{"id":9,"method":"login.save","url":"https://a.com/","password":"p","title":"A","username":"u","createNew":true,"vaultID":"v"}"#)
            == BrowserRequest(id: 9, method: .loginSave, url: "https://a.com/", username: "u", password: "p", title: "A", vaultID: "v", createNew: true))
        #expect(try request(#"{"id":10,"method":"from.the.future"}"#).method == .unsupported)
    }

    @Test("Responses as the extension reads them")
    func responses() throws {
        let match = BrowserResponse.Match(itemID: "i", title: "t", username: "u", hasCode: true, hasPassword: true,
                                          favorite: true, urls: ["a.com"], vaultID: "v")
        let response = BrowserResponse(
            id: 1, error: "e", locked: true, matches: [match], username: "u", password: "p", savedItemID: "s", submit: true,
            unchanged: true, version: 2, next: 1, candidates: [match], vaults: [.init(id: "v", name: "n")], code: "1",
            generated: "g", strength: 4, icons: ["i": "png"])
        let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any])
        #expect(Set(object.keys) == [
            "id", "error", "locked", "matches", "username", "password", "savedItemID", "submit", "unchanged", "version",
            "next", "candidates", "vaults", "code", "generated", "strength", "icons",
        ])
        let first = try #require((object["matches"] as? [[String: Any]])?.first)
        #expect(Set(first.keys) == ["itemID", "title", "username", "hasCode", "hasPassword", "favorite", "urls", "vaultID"])
    }

    @Test("The generator offers only separators the app knows")
    func separators() {
        for name in ["hyphens", "spaces", "periods", "commas", "underscores", "numbers", "numbersAndSymbols"] {
            #expect(PasswordGenerator.Separator(rawValue: name) != nil, "\(name)")
        }
    }
}
