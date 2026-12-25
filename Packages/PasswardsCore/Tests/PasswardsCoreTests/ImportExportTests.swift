import Testing
import Foundation
import ZIPFoundation
@testable import PasswardsCore

@Suite("1PUX import")
struct OnePuxTests {

    /// Builds a real .1pux (ZIP) at a temp URL with the given entries.
    private func makeOnePux(exportData: Data, files: [(name: String, data: Data)] = []) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-\(UUID().uuidString).1pux")
        let archive = try Archive(url: url, accessMode: .create)
        func add(_ path: String, _ payload: Data) throws {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(payload.count)) { position, size in
                let start = Int(position)
                return payload.subdata(in: start..<min(start + size, payload.count))
            }
        }
        try add("export.data", exportData)
        for file in files { try add("files/\(file.name)", file.data) }
        return url
    }

    @Test func importArchiveRoundTrip() throws {
        let url = try makeOnePux(exportData: Data(Self.fixture.utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try OnePuxImporter().importArchive(at: url)
        #expect(summary.vaults.first?.items.count == 3)
    }

    @Test func oversizedExportDataIsRejected() throws {
        // A decompression bomb: export.data far larger than the cap must throw
        // rather than allocate unbounded memory.
        let url = try makeOnePux(exportData: Data(count: 4096))
        defer { try? FileManager.default.removeItem(at: url) }
        let importer = OnePuxImporter(maxExportDataSize: 1024)
        #expect(throws: OnePuxImporter.ImportError.self) {
            _ = try importer.importArchive(at: url)
        }
    }

    @Test func oversizedAttachmentIsSkippedNotFatal() throws {
        // An over-cap file entry is skipped (best-effort), import still succeeds.
        let url = try makeOnePux(exportData: Data(Self.fixture.utf8),
                                 files: [(name: "doc__big.bin", data: Data(count: 8192))])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try OnePuxImporter(maxAttachmentSize: 1024).importArchive(at: url)
        #expect(summary.vaults.first?.items.count == 3)
    }

    @Test func tooManyFileEntriesIsRejected() throws {
        let files = (0..<5).map { (name: "doc\($0)__f.bin", data: Data([0x01])) }
        let url = try makeOnePux(exportData: Data(Self.fixture.utf8), files: files)
        defer { try? FileManager.default.removeItem(at: url) }
        let importer = OnePuxImporter(maxFileEntries: 2)
        #expect(throws: OnePuxImporter.ImportError.self) {
            _ = try importer.importArchive(at: url)
        }
    }
    static let fixture = """
    {
      "accounts": [{
        "attrs": {"name": "Michael"},
        "vaults": [{
          "attrs": {"uuid": "v1", "name": "Personal"},
          "items": [
            {
              "uuid": "item1",
              "categoryUuid": "001",
              "favIndex": 1,
              "createdAt": 1600000000,
              "updatedAt": 1700000000,
              "state": "active",
              "overview": {
                "title": "GitHub",
                "subtitle": "michael",
                "url": "https://github.com",
                "urls": [{"label": "site", "url": "https://github.com"}],
                "tags": ["dev", "work/code"]
              },
              "details": {
                "loginFields": [
                  {"value": "michael", "designation": "username", "name": "username", "fieldType": "T"},
                  {"value": "hunter2", "designation": "password", "name": "password", "fieldType": "P"}
                ],
                "notesPlain": "my github note",
                "sections": [{
                  "title": "Extra",
                  "fields": [
                    {"title": "one-time password", "id": "totp", "value": {"totp": "JBSWY3DPEHPK3PXP"}},
                    {"title": "recovery email", "id": "em", "value": {"email": {"email_address": "m@x.com"}}},
                    {"title": "member since", "id": "my", "value": {"monthYear": 202103}},
                    {"title": "birth date", "id": "bd", "value": {"date": 631152000}},
                    {"title": "home", "id": "addr", "value": {"address": {"street": "1 Main St", "city": "Tel Aviv", "country": "IL"}}}
                  ]
                }],
                "passwordHistory": [{"value": "oldpass", "time": 1500000000}]
              }
            },
            {
              "uuid": "item2",
              "categoryUuid": "002",
              "overview": {"title": "Visa", "subtitle": ""},
              "details": {
                "sections": [{
                  "title": "",
                  "fields": [
                    {"title": "number", "id": "ccnum", "value": {"creditCardNumber": "4111111111111111"}},
                    {"title": "expiry date", "id": "expiry", "value": {"monthYear": 202712}}
                  ]
                }]
              }
            },
            {
              "uuid": "item3",
              "categoryUuid": "003",
              "state": "archived",
              "overview": {"title": "Note"},
              "details": {"notesPlain": "secret note body"}
            }
          ]
        }]
      }]
    }
    """

    @Test func parsesFixture() throws {
        let summary = try OnePuxImporter().parse(jsonData: Data(Self.fixture.utf8))
        #expect(summary.vaults.count == 1)
        let vault = summary.vaults[0]
        #expect(vault.name == "Personal")
        #expect(vault.items.count == 3)
        #expect(summary.skippedItems == 0)

        let github = vault.items[0]
        #expect(github.overview.title == "GitHub")
        #expect(github.overview.category == .login)
        #expect(github.overview.isFavorite)
        #expect(github.overview.tags == ["dev", "work/code"])
        #expect(github.overview.urls == ["https://github.com"])
        #expect(github.details.firstField(withPurpose: .username)?.value == "michael")
        #expect(github.details.firstField(withPurpose: .password)?.value == "hunter2")
        #expect(github.details.firstField(ofKind: .otp)?.value == "JBSWY3DPEHPK3PXP")
        #expect(github.details.firstField(ofKind: .email)?.value == "m@x.com")
        #expect(github.details.firstField(ofKind: .monthYear)?.value == "2021-03")
        #expect(github.details.firstField(ofKind: .date)?.value == "1990-01-01")
        #expect(github.details.firstField(ofKind: .address)?.value.contains("Tel Aviv") == true)
        #expect(github.details.notes == "my github note")
        #expect(github.details.passwordHistory.first?.value == "oldpass")
        #expect(github.createdAt == Date(timeIntervalSince1970: 1_600_000_000))

        let visa = vault.items[1]
        #expect(visa.overview.category == .creditCard)
        #expect(visa.details.firstField(withPurpose: .password)?.value == "4111111111111111")

        let note = vault.items[2]
        #expect(note.overview.category == .secureNote)
        #expect(note.overview.isArchived)
        #expect(note.details.notes == "secret note body")
    }

    @Test func importsIntoEncryptedStore() async throws {
        let env = try await TestEnvironment.make()
        let summary = try OnePuxImporter().parse(jsonData: Data(Self.fixture.utf8))
        for var item in summary.vaults[0].items {
            item.vaultID = env.vault.id
            try await env.items.create(item)
        }
        let all = try await env.items.allItems()
        #expect(all.count == 3)
        let github = try #require(all.first { $0.overview.title == "GitHub" })
        #expect(github.details.firstField(withPurpose: .password)?.value == "hunter2")
    }
}

@Suite("CSV import/export")
struct CSVTests {
    @Test func chromeStyle() throws {
        let csv = """
        name,url,username,password
        GitHub,https://github.com,michael,hunter2
        "Comma, Site",https://x.com,user,"pa""ss,word"
        """
        let result = try CSVImporter().importCSV(data: Data(csv.utf8))
        #expect(result.items.count == 2)
        #expect(result.items[0].overview.title == "GitHub")
        #expect(result.items[0].details.firstField(withPurpose: .password)?.value == "hunter2")
        #expect(result.items[1].overview.title == "Comma, Site")
        #expect(result.items[1].details.firstField(withPurpose: .password)?.value == "pa\"ss,word")
    }

    @Test func bitwardenStyle() throws {
        let csv = """
        folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp
        ,,login,Example,some note,,0,https://example.com,user@x.com,secretpw,JBSWY3DP
        """
        let result = try CSVImporter().importCSV(data: Data(csv.utf8))
        #expect(result.items.count == 1)
        let item = result.items[0]
        #expect(item.overview.title == "Example")
        #expect(item.details.firstField(withPurpose: .username)?.value == "user@x.com")
        #expect(item.details.firstField(ofKind: .otp)?.value == "JBSWY3DP")
        #expect(item.details.notes == "some note")
    }

    @Test func unusableHeaderThrows() {
        #expect(throws: CSVImporter.ImportError.self) {
            _ = try CSVImporter().importCSV(data: Data("a,b,c\n1,2,3".utf8))
        }
    }

    @Test func exportImportRoundTrip() throws {
        var item = VaultItem(vaultID: "v")
        item.overview = ItemOverview(title: "Site, with comma", subtitle: "u", urls: ["https://s.com"], tags: ["t1"], category: .login)
        item.details = ItemDetails(sections: [ItemSection(fields: [
            ItemField(label: "username", kind: .text, value: "u", purpose: .username),
            ItemField(label: "password", kind: .concealed, value: "p\"w,x", purpose: .password),
        ])], notes: "line1\nline2")

        let csv = Exporters.csv(items: [item])
        let reimported = try CSVImporter().importCSV(data: csv)
        #expect(reimported.items.count == 1)
        #expect(reimported.items[0].overview.title == "Site, with comma")
        #expect(reimported.items[0].details.firstField(withPurpose: .password)?.value == "p\"w,x")
        #expect(reimported.items[0].details.notes == "line1\nline2")
    }

    /// Replaces an earlier rule that put an apostrophe before =, +, - and @. That
    /// protected spreadsheets but stored wrong passwords on import. The values are
    /// now exact, and the export dialog warns about them instead.
    @Test func csvKeepsFormulaLikeValuesAndFlagsThem() throws {
        var item = VaultItem(vaultID: "v")
        item.overview = ItemOverview(title: "=HYPERLINK(\"http://evil\")", category: .login)
        item.details = ItemDetails(sections: [ItemSection(fields: [
            ItemField(label: "password", kind: .concealed, value: "@cmd|'/c calc'", purpose: .password),
        ])])
        let back = try #require(try CSVImporter().importCSV(data: Exporters.csv(items: [item])).items.first)
        #expect(back.overview.title == item.overview.title)
        #expect(back.details.firstField(withPurpose: .password)?.value == "@cmd|'/c calc'")

        #expect(Exporters.looksLikeFormula(item))
        item.overview.title = "a=b"
        #expect(Exporters.looksLikeFormula(item)) // the password still does
        item.details.sections[0].fields[0].value = "plain-1"
        #expect(!Exporters.looksLikeFormula(item))
    }

    @Test(arguments: ["=1+1", "+44", "-x", "@a", " padded ", "\ttab", "q\"uote", "a,b;c", "two\nlines", "cr\r\nlf", "'", "é\"\u{301}", "🔑\"", "'=x"])
    func csvRoundTripIsExact(value: String) throws {
        for category in [PasswardsCore.Category.login, .password] {
            var item = VaultItem(vaultID: "v")
            item.overview = ItemOverview(title: value, urls: ["https://a.com/?q=1,2", "https://b.com"], tags: ["one", "a;b", "c,d"],
                                         isFavorite: true, isArchived: true, category: category)
            item.details = ItemDetails(sections: [ItemSection(fields: [
                ItemField(label: "username", kind: .text, value: value, purpose: .username),
                ItemField(label: "password", kind: .concealed, value: value, purpose: .password),
                ItemField(label: "one-time password", kind: .otp, value: "otpauth://totp/a?secret=JBSWY3DPEHPK3PXP"),
            ])], notes: value)
            let back = try #require(try CSVImporter().importCSV(data: Exporters.csv(items: [item])).items.first)
            #expect(back.overview == item.overview)
            #expect(back.details.notes == value)
            #expect(back.details.firstField(withPurpose: .username)?.value == value)
            #expect(back.details.firstField(withPurpose: .password)?.value == value)
            #expect(back.details.firstField(ofKind: .otp)?.value == "otpauth://totp/a?secret=JBSWY3DPEHPK3PXP")
        }
    }

    @Test func singleTagWithACommaSurvives() throws {
        var item = VaultItem(vaultID: "v", overview: ItemOverview(title: "x", tags: ["a, b"]))
        item.details = ItemDetails(sections: [ItemSection(fields: [ItemField(label: "password", kind: .concealed, value: "p", purpose: .password)])])
        #expect(try CSVImporter().importCSV(data: Exporters.csv(items: [item])).items.first?.overview.tags == ["a, b"])
    }

    // MARK: Files from spreadsheets

    @Test func byteOrderMarkDoesNotHideTheFirstColumn() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("title,password\nGitHub,pw".utf8)
        #expect(try CSVImporter().importCSV(data: data).items.first?.overview.title == "GitHub")
        let utf16 = try #require("title\tpassword\nGitHub\tpw".data(using: .utf16))
        #expect(try CSVImporter().importCSV(data: utf16).items.first?.overview.title == "GitHub")
    }

    @Test func semicolonsAndWindowsText() throws {
        let data = try #require("title;password\r\nCafé;é,1".data(using: .windowsCP1252))
        let item = try #require(try CSVImporter().importCSV(data: data).items.first)
        #expect(item.overview.title == "Café")
        #expect(item.details.firstField(withPurpose: .password)?.value == "é,1")
    }

    @Test func openQuoteIsAnErrorNotOneHugeRow() {
        #expect(throws: ImportError.unfinishedQuote) {
            _ = try CSVImporter().importCSV(data: Data("title,password\nA,\"open\nB,2".utf8))
        }
    }

    @Test func emptyRowsAreReported() throws {
        let result = try CSVImporter().importCSV(data: Data("title,password\nA,1\n,\nB,2".utf8))
        #expect(result.items.count == 2)
        #expect(result.issues.map(\.item) == ["Row 3"])
    }

    // MARK: Other apps

    private func only(_ csv: String) throws -> VaultItem {
        let result = try CSVImporter().importCSV(data: Data(csv.utf8))
        #expect(result.items.count == 1)
        return try #require(result.items.first)
    }

    @Test func appleStyle() throws {
        let item = try only("Title,URL,Username,Password,Notes,OTPAuth\nSite (me),https://s.com/,me,pw,hi,otpauth://totp/x?secret=ABC")
        #expect(item.overview.title == "Site (me)")
        #expect(item.overview.urls == ["https://s.com/"])
        #expect(item.details.notes == "hi")
        #expect(item.details.firstField(ofKind: .otp) != nil)
    }

    @Test func firefoxStyle() throws {
        let item = try only("""
        "url","username","password","httpRealm","formActionOrigin","guid","timeCreated","timeLastUsed","timePasswordChanged"
        "https://www.example.com","me","pw",,"https://www.example.com","{abc}","1600000000000","1700000000000","1650000000000"
        """)
        #expect(item.overview.title == "example.com")
        #expect(item.createdAt == Date(timeIntervalSince1970: 1_600_000_000))
        #expect(item.updatedAt == Date(timeIntervalSince1970: 1_650_000_000))
        #expect(item.details.sections.count == 1) // no bookkeeping fields
    }

    @Test func lastPassStyle() throws {
        let result = try CSVImporter().importCSV(data: Data("""
        url,username,password,totp,extra,name,grouping,fav
        https://a.com,me,pw,,,A,Work,1
        http://sn,,,,"NoteType:Server
        Hostname:h",My Note,,0
        http://,x,y,,,No Site,,0
        """.utf8))
        #expect(result.items.map(\.overview.category) == [.login, .secureNote, .login])
        #expect(result.items[0].overview.tags == ["Work"])
        #expect(result.items[0].overview.isFavorite)
        #expect(result.items[1].details.notes == "NoteType:Server\nHostname:h")
        #expect(result.items[2].overview.urls.isEmpty)
    }

    @Test func dashlaneStyle() throws {
        let item = try only("username,username2,username3,title,password,note,url,category,otpUrl\nme,alt@x.com,,Site,pw,n,https://s.com,Work,otpauth://totp/a?secret=ABC")
        #expect(item.overview.tags == ["Work"])
        #expect(item.details.sections.last?.fields.map(\.label) == ["username2"])
        #expect(item.details.firstField(ofKind: .otp) != nil)
        #expect(try only("title,note\nWifi,secret text").overview.category == .secureNote)
    }

    @Test func keePassStyle() throws {
        let item = try only("""
        "Group","Title","Username","Password","URL","Notes","TOTP","Icon","Last Modified","Created"
        "Root/Bank","A","me","pw","https://a.com","n","","0","2023-01-02T03:04:05Z","2020-01-02T03:04:05Z"
        """)
        #expect(item.overview.tags == ["Root/Bank"])
        #expect(item.createdAt < item.updatedAt)
        #expect(try only("\"Account\",\"Login Name\",\"Password\",\"Web Site\",\"Comments\"\n\"A\",\"me\",\"pw\",\"https://a.com\",\"c\"").details.notes == "c")
    }

    @Test func bitwardenCSVExtras() throws {
        let item = try only("""
        folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp
        Work,1,login,A,,"PIN: 1234
        city: Haifa",0,"https://a.com,https://b.com/x,y",me,pw,
        """)
        #expect(item.overview.urls == ["https://a.com", "https://b.com/x,y"])
        #expect(item.details.sections.last?.fields.map(\.value) == ["1234", "Haifa"])
        #expect(item.details.sections.last?.fields.first?.kind == .concealed)
    }

    @Test func columnsCanBeChosenByHand() throws {
        let table = try CSVTable(data: Data("a,b,c\nSite,me,pw".utf8))
        #expect(!CSVImporter.isUsable(CSVImporter.columns(for: table.headers)))
        let item = try #require(CSVImporter().items(from: table, columns: [.title, .username, .password]).items.first)
        #expect(item.details.firstField(withPurpose: .password)?.value == "pw")
        #expect(table.withoutHeaders.rows.count == 2)
        // Unknown columns are kept unless the user says otherwise.
        #expect(CSVImporter.columns(for: ["title", "password", "shoe size"]) == [.title, .password, .extraField])
    }

    @Test("A kind given to a second column doesn't make the first one's values disappear")
    func columnRolesMove() throws {
        var columns: [CSVColumn] = [.title, .password, .extraField, .ignore]
        CSVImporter.assign(.password, to: 2, in: &columns)
        #expect(columns == [.title, .extraField, .password, .ignore])
        CSVImporter.assign(.ignore, to: 0, in: &columns)
        #expect(columns == [.ignore, .extraField, .password, .ignore])
        CSVImporter.assign(.extraField, to: 0, in: &columns)
        #expect(columns == [.extraField, .extraField, .password, .ignore])
    }

    @Test("A row with more values than columns is imported and reported")
    func rowWithTooManyValues() throws {
        let result = try CSVImporter().importCSV(data: Data("title,username,password\nA,me,one,two\nB,me,pw,,".utf8))
        #expect(result.items.count == 2)
        #expect(result.issues.map(\.item) == ["Row 2: A"])
        #expect(result.issues.map(\.kind) == [.incomplete])
    }

    @Test func firstRowWithoutHeadersIsExact() throws {
        let table = try CSVTable(data: Data("A,\" pw \"\nB,x".utf8)).withoutHeaders
        let items = CSVImporter().items(from: table, columns: [.title, .password]).items
        #expect(items.map { $0.details.firstField(withPurpose: .password)?.value } == [" pw ", "x"])
    }

    @Test func jsonExportStructure() throws {
        var item = VaultItem(vaultID: "v")
        item.overview = ItemOverview(title: "Anything", category: .passport)
        item.details = ItemDetails(sections: CategoryTemplates.template(for: .passport))
        let vault = Vault(id: "v", attributes: VaultAttributes(name: "Personal"))
        let data = try Exporters.json(vaults: [ExportedVault(vault: vault, items: [item])])
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(decoded?["format"] as? String == "passwards-export")
        let vaults = decoded?["vaults"] as? [[String: Any]]
        #expect(vaults?.first?["name"] as? String == "Personal")
        #expect((vaults?.first?["items"] as? [[String: Any]])?.count == 1)
    }

    @Test("The apostrophe our earlier exports put before a formula is taken away again, only in those files")
    func guardedExport() throws {
        let rows = "\n'=a,me,'=abc1,,https://a.com,'-n,\nb,me,'abc,,,,"
        func passwords(_ header: String) throws -> [String?] {
            try CSVImporter().importCSV(data: Data((header + rows).utf8)).items.map { $0.details.firstField(withPurpose: .password)?.value }
        }
        #expect(try passwords("Title,Username,Password,OTPAuth,URL,Notes,Tags") == ["=abc1", "'abc"])
        #expect(try passwords("Title,Username,Password,OTPAuth,URL,Notes,Labels") == ["'=abc1", "'abc"])
    }
}
