import Foundation
import Testing
@testable import PasswardsCore

@Suite struct ItemPageTests {
    // MARK: Layout

    @Test func mainCardHoldsTheFirstSectionWithoutWebsites() {
        var sections = CategoryTemplates.template(for: .login)
        for index in sections[0].fields.indices { sections[0].fields[index].value = "value" }
        sections[0].fields.append(ItemField(label: "empty", kind: .text))
        sections[0].fields.append(ItemField(label: "other", kind: .linkedItem, value: "ID"))
        sections.append(ItemSection(title: "Extra", fields: [ItemField(label: "site", kind: .url, value: "a.com"), ItemField(label: "none", kind: .text)]))
        sections.append(ItemSection(title: "Nothing in it", fields: [ItemField(label: "none", kind: .text)]))
        let layout = ItemPageLayout(category: .login, details: ItemDetails(sections: sections))
        #expect(layout.main.map(\.label) == ["username", "password", "one-time password"])
        #expect(layout.websites.map(\.label) == ["website"])
        #expect(layout.related.map(\.label) == ["other"])
        #expect(layout.sections.map(\.title) == ["Extra"])
        #expect(layout.sections[0].fields.map(\.label) == ["site"])
    }

    /// Every field with a value must be somewhere on the page, whatever the category.
    @Test(arguments: PasswardsCore.Category.allCases + [.unknown("future")]) func nothingIsLeftOut(category: PasswardsCore.Category) {
        var sections = CategoryTemplates.template(for: category)
        sections.append(ItemSection(fields: [ItemField(label: "loose", kind: .linkedItem), ItemField(label: "text", kind: .text)]))
        for s in sections.indices { for f in sections[s].fields.indices { sections[s].fields[f].value = "x" } }
        let layout = ItemPageLayout(category: category, details: ItemDetails(sections: sections))
        let shown = layout.main + layout.websites + layout.related + layout.sections.flatMap(\.fields)
        #expect(Set(shown.map(\.id)) == Set(sections.flatMap(\.fields).map(\.id)))
        #expect(shown.count == sections.flatMap(\.fields).count)
    }

    @Test func aSecureNotesOwnSectionIsNotACard() {
        let section = ItemSection(title: "Mine", fields: [ItemField(label: "a", kind: .text, value: "b")])
        let layout = ItemPageLayout(category: .secureNote, details: ItemDetails(sections: [section]))
        #expect(layout.main.isEmpty && layout.sections == [section])
        #expect(ItemPageLayout(category: .login, details: ItemDetails(sections: [section])).sections == [section])
    }

    @Test(arguments: [
        ("https://a.com:8443/x?q=1#top", "https://", "a.com:8443", "/x?q=1#top"),
        ("httpbin.org", "", "httpbin.org", ""),
        ("ssh://me@host", "ssh://", "me@host", ""),
        ("a.com?next=https://b.com", "a.com?next=https://", "b.com", ""),
        ("", "", "", ""),
    ]) func addressPartsKeepTheWholeAddress(address: String, scheme: String, host: String, rest: String) {
        let parts = AddressParts(address)
        #expect(parts.scheme + parts.host + parts.rest == address)
        if !address.contains("?next=") { #expect((parts.scheme, parts.host, parts.rest) == (scheme, host, rest)) }
    }

    @Test func datesUseTheSystemFormat() {
        let us = Locale(identifier: "en_US"), german = Locale(identifier: "de_DE")
        #expect(FieldDate.display("2027-05-01", locale: us) == "May 1, 2027")
        #expect(FieldDate.display("2027-05-01", locale: german) == "1. Mai 2027")
        #expect(FieldDate.display("2027-05", locale: us) == "05/2027")
        for odd in ["", "05/27", "2027-13", "2027-02-30", "2027-05-", "soon", "2027-05-01T10:00"] {
            #expect(FieldDate.display(odd, locale: us) == odd)
        }
    }

    // MARK: Large Type and history

    @Test func previousPasswordsHaveTheirOwnIDs() {
        let same = Date(timeIntervalSince1970: 0), later = Date(timeIntervalSince1970: 100)
        let details = ItemDetails(passwordHistory: [
            .init(value: "one", replacedAt: same), .init(value: "two", replacedAt: same), .init(value: "three", replacedAt: later),
        ])
        #expect(details.previousPasswords.map(\.entry.value) == ["three", "two", "one"])
        #expect(Set(details.previousPasswords.map(\.id)).count == 3)
        for (id, entry) in details.previousPasswords {
            #expect(LargeTypeTarget(itemID: "i", source: .previousPassword(id)).resolve(in: details)?.content == .text(entry.value))
        }
    }

    @Test func largeTypeFollowsTheFieldAndNeverHoldsItsValue() throws {
        var secret = ItemField(label: "password", kind: .concealed, value: "hunter-secret")
        let code = ItemField(label: "code", kind: .otp, value: "JBSWY3DPEHPK3PXP")
        let broken = ItemField(label: "code", kind: .otp, value: "not a key!")
        let target = LargeTypeTarget(itemID: "item", source: .field(secret.id))
        #expect(!String(decoding: try JSONEncoder().encode(target), as: UTF8.self).contains("hunter"))
        #expect(try JSONDecoder().decode(LargeTypeTarget.self, from: JSONEncoder().encode(target)) == target)

        func details(_ fields: ItemField...) -> ItemDetails { ItemDetails(sections: [ItemSection(fields: fields)]) }
        #expect(target.resolve(in: details(secret))?.content == .text("hunter-secret"))
        secret.value = "changed"
        #expect(target.resolve(in: details(secret))?.content == .text("changed"))
        #expect(target.resolve(in: details()) == nil)

        let generator = try #require(TOTPGenerator(userInput: code.value))
        #expect(LargeTypeTarget(itemID: "i", source: .field(code.id)).resolve(in: details(code))?.content == .oneTimePassword(generator))
        // An unusable setup key must not be shown in place of a code.
        #expect(LargeTypeTarget(itemID: "i", source: .field(broken.id)).resolve(in: details(broken)) == nil)
    }

    // MARK: Wi-Fi

    @Test func wifiTextEscapesSpecialCharacters() {
        #expect(WiFiQR(network: "Home", password: "pass word").text == "WIFI:T:WPA;S:Home;P:pass word;;")
        #expect(WiFiQR(network: #"a;b,c:d"e\f"#, password: #"\;"#).text == #"WIFI:T:WPA;S:a\;b\,c\:d\"e\\f;P:\\\;;;"#)
        #expect(WiFiQR(network: "Old", password: "x", security: "WEP 128").text == "WIFI:T:WEP;S:Old;P:x;;")
        #expect(WiFiQR(network: "Cafe", password: "", security: "WPA2").text == "WIFI:T:nopass;S:Cafe;;")
    }

    @Test func wifiComesFromARouterItem() {
        var item = VaultItem(vaultID: "v")
        item.overview.category = .wirelessRouter
        item.details.sections = CategoryTemplates.template(for: .wirelessRouter)
        #expect(WiFiQR(item) == nil)
        for index in item.details.sections[0].fields.indices {
            item.details.sections[0].fields[index].value = item.details.sections[0].fields[index].label.uppercased()
        }
        #expect(WiFiQR(item) == WiFiQR(network: "NETWORK NAME", password: "WIRELESS NETWORK PASSWORD", security: "WIRELESS SECURITY"))
        item.overview.category = .login
        #expect(WiFiQR(item) == nil)
    }

    // MARK: JWT

    private func token(_ header: String, _ payload: String) -> String {
        func part(_ text: String) -> String {
            Data(text.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        }
        return part(header) + "." + part(payload) + ".c2ln"
    }

    @Test func decodesAToken() throws {
        let text = token(#"{"typ":"JWT","alg":"HS256"}"#, #"{"sub":"é, {\"x\"} ?>","n":1.10,"list":[1,{}],"none":[],"iat":1516239022,"exp":1516242622}"#)
        let decoded = try #require(DecodedJWT("  \(text)\n"))
        #expect(decoded.header == "{\n  \"typ\": \"JWT\",\n  \"alg\": \"HS256\"\n}")
        #expect(decoded.payload == """
        {
          "sub": "é, {\\"x\\"} ?>",
          "n": 1.10,
          "list": [
            1,
            {}
          ],
          "none": [],
          "iat": 1516239022,
          "exp": 1516242622
        }
        """)
        #expect(decoded.issuedAt == Date(timeIntervalSince1970: 1_516_239_022))
        #expect(decoded.expiresAt == Date(timeIntervalSince1970: 1_516_242_622))
    }

    @Test func refusesWhatIsNotAToken() {
        let good = token(#"{"alg":"none"}"#, "{}")
        #expect(DecodedJWT(good) != nil)
        for bad in ["", "..", "a.b.c", "www.example.com", "1.2.3", good + ".x", String(good.dropLast(6)),
                    token("[]", "{}"), token(#"{"alg":"x"}"#, "nonsense"), token("{}", "{}")] {
            #expect(DecodedJWT(bad) == nil, "\(bad)")
        }
        #expect(DecodedJWT(token(#"{"alg":"x"}"#, #"{"exp":1e300,"iat":-5}"#))?.expiresAt == nil)
    }

    // MARK: Fixing an unsecured website

    @Test func httpsOnlyWhereWatchtowerAsksForIt() async {
        func item(_ addresses: [String]) -> VaultItem {
            var item = VaultItem(vaultID: "v")
            item.overview.category = .login
            item.overview.urls = addresses
            item.details.sections = [ItemSection(fields: addresses.map { ItemField(label: "website", kind: .url, value: $0) })]
            return item
        }
        let flagged = ["http://example.com/a?b=http://c.com", " HTTP://example.com:8080"]
        let kept = ["http://192.168.1.1/admin", "http://localhost:3000", "http://router", "http://nas.local", "https://a.com",
                    "a.com", "ssh://http.example.com", "not a website"]
        var fixed = item(flagged + kept)
        let note = ItemField(label: "note", kind: .text, value: "http://example.com")
        fixed.details.sections[0].fields.append(note)
        #expect(await WatchtowerAuditor(hibp: nil).audit(items: [fixed]).items(for: .unsecuredWebsites) == [fixed.id])

        fixed.details.useHTTPS()
        let values = fixed.details.sections[0].fields.map(\.value)
        #expect(values == ["https://example.com/a?b=http://c.com", " https://example.com:8080"] + kept + [note.value])
        fixed.overview.urls = fixed.details.sections[0].fields.filter { $0.kind == .url }.map(\.value)
        #expect(await WatchtowerAuditor(hibp: nil).audit(items: [fixed]).items(for: .unsecuredWebsites).isEmpty)
    }

    /// The rule for filling belongs to the address, so it has to move along with it.
    @Test func httpsKeepsTheRuleForFilling() async {
        var item = VaultItem(vaultID: "v")
        item.overview.category = .login
        item.overview.urls = ["http://example.com"]
        item.details.sections = [ItemSection(fields: [ItemField(label: "website", kind: .url, value: "http://example.com", autofillRule: .exactHost)])]
        item.applyAutofillRules()
        #expect(item.overview.autofillRules == ["http://example.com": .exactHost])
        item.details.useHTTPS()
        item.overview.urls = ["https://example.com"]
        item.applyAutofillRules()
        #expect(item.overview.autofillRules == ["https://example.com": .exactHost])
        #expect(await WatchtowerAuditor(hibp: nil).audit(items: [item]).items(for: .unsecuredWebsites).isEmpty)
    }

    // MARK: File names

    @Test func fileNamesStayInTheirFolderAndFitOnDisk() throws {
        #expect(SafeFilename.of("scan.pdf") == "scan.pdf")
        #expect(SafeFilename.of("../../etc/passwd") == ".._.._etc_passwd")
        for name in ["", ".", ".."] { #expect(SafeFilename.of(name) == "file") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for letter in ["a", "ש", "漢", "👩‍👩‍👧‍👦"] {
            let name = SafeFilename.of(String(repeating: letter, count: 199) + ".pdf")
            #expect(name.hasSuffix(letter + ".pdf"))
            #expect(FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data()))
        }
    }
}
