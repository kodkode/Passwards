import Foundation
import Testing
import ZIPFoundation
@testable import PasswardsCore

/// A vault with attachments in a temporary folder.
private struct TransferEnvironment {
    let base: TestEnvironment
    let attachments: AttachmentStore
    let folder: URL

    static func make() async throws -> TransferEnvironment {
        let base = try await TestEnvironment.make()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("transfer-\(UUID().uuidString)")
        let attachments = try AttachmentStore(database: base.database, keyStore: base.keyStore, directory: folder.appendingPathComponent("Attachments"))
        return TransferEnvironment(base: base, attachments: attachments, folder: folder)
    }

    var writer: ImportWriter { ImportWriter(vaults: base.vaults, attachments: attachments) }
    func remove() { try? FileManager.default.removeItem(at: folder) }
    func storedFiles() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: attachments.directory.path) }

    /// Exports every vault to a 1PUX file.
    func export() async throws -> URL {
        let items = try await base.items.allItems()
        let vaults = try await base.vaults.allVaults().map { vault in ExportedVault(vault: vault, items: items.filter { $0.vaultID == vault.id }) }
        let url = folder.appendingPathComponent("\(UUID().uuidString).1pux")
        let result = try await OnePuxExport.write(vaults, attachments: attachments, accountID: "acc", email: "t@example.com", to: url)
        #expect(result.issues.isEmpty)
        return url
    }
}

@Suite("1PUX files")
struct OnePuxRoundTripTests {
    private let day = Date(timeIntervalSince1970: 1_700_000_000.25)

    /// One item per category, with a value in every template field.
    private func everyCategory(vaultID: String) -> [VaultItem] {
        PasswardsCore.Category.allCases.map { category in
            var sections = CategoryTemplates.template(for: category)
            for s in sections.indices {
                for f in sections[s].fields.indices {
                    sections[s].fields[f].value = switch sections[s].fields[f].kind {
                    case .date: "1985-07-14"
                    case .monthYear: "2031-09"
                    case .url: "https://\(category.rawValue).example.com/\(s)\(f)"
                    case .address: "1 Main St\nTel Aviv"
                    case .file: ""
                    default: "value \(s).\(f)"
                    }
                }
            }
            var item = VaultItem(vaultID: vaultID, createdAt: day, updatedAt: day)
            item.overview = ItemOverview(title: "My \(category.displayName)", tags: ["a", "b/c"], isFavorite: true, category: category)
            item.details = ItemDetails(sections: sections, notes: "**note**\n\"quoted\"", passwordHistory: [PasswordHistoryEntry(value: "old", replacedAt: day)])
            item.overview.urls = sections.flatMap(\.fields).filter { $0.kind == .url }.map(\.value)
            return item
        }
    }

    private struct Field: Equatable { var label: String, kind: FieldKind, value: String, purpose: FieldPurpose? }
    private func content(_ item: VaultItem) -> [[Field]] {
        item.details.sections.map { $0.fields.filter { !$0.value.isEmpty }.map { Field(label: $0.label, kind: $0.kind, value: $0.value, purpose: $0.purpose) } }
            .filter { !$0.isEmpty }
    }

    @Test("Our own 1PUX file reads back exactly, attachments included")
    func exactRoundTrip() async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        var originals = everyCategory(vaultID: env.base.vault.id)
        // Things 1PUX has no place for.
        originals[0].overview.iconSymbol = "star.fill"
        originals[0].overview.iconColor = "red"
        originals[0].overview.isArchived = true
        originals[0].overview.watchtowerExclusions = ["weak"]
        originals[0].details.sections[0].fields.reverse()
        originals[0].details.sections[0].fields[0].label = "renamed"
        originals[0].details.sections.append(ItemSection(title: "Later", fields: [ItemField(label: "x", kind: .unknown("passkey"), value: "y")]))
        for item in originals { try await env.base.items.create(item) }

        let file = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let document = try #require(originals.firstIndex { $0.overview.category == .document })
        originals[document].details.sections[0].fields[0].value = try await env.attachments.add(data: file, filename: "a/b_c.pdf", itemID: originals[document].id)
        try await env.base.items.update(originals[document])
        originals[document] = try #require(try await env.base.items.item(id: originals[document].id)) // new edit date
        let url = try await env.export()

        let target = try await TransferEnvironment.make()
        defer { target.remove() }
        let batch = try OnePuxImporter().importArchive(at: url)
        #expect(batch.issues.isEmpty)
        let result = try await target.writer.write(batch, to: .vaultsFromFile)
        #expect(result.issues.isEmpty)
        #expect(result.fileCount == 1)
        #expect(result.vaults.map(\.attributes.name) == ["Personal 2"])

        let stored = try await target.base.items.allItems()
        #expect(stored.count == originals.count)
        for original in originals {
            let copy = try #require(stored.first { $0.overview.title == original.overview.title })
            #expect(copy.id != original.id)
            #expect(copy.overview == original.overview)
            #expect(abs(copy.updatedAt.timeIntervalSince(original.updatedAt)) < 0.002)
            #expect(copy.details.notes == original.details.notes)
            #expect(copy.details.passwordHistory.map(\.value) == ["old"])
            if original.overview.category == .document {
                let id = try #require(copy.details.firstField(ofKind: .file)?.value)
                #expect(id != original.details.sections[0].fields[0].value)
                #expect(try await target.attachments.decrypt(attachmentID: id) == file)
                #expect(try await target.attachments.metadata(attachmentID: id).filename == "a/b_c.pdf")
            } else {
                #expect(copy.details.sections == original.details.sections)
            }
        }
    }

    @Test("Custom icons, sign-in links, autofill rules and the vault description come across", arguments: [false, true])
    func newerFields(intoOneVault: Bool) async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        let vault = env.base.vault.id
        let google = VaultItem(vaultID: vault, overview: ItemOverview(title: "Google"))
        try await env.base.items.create(google)
        var item = VaultItem(vaultID: vault, overview: ItemOverview(title: "Shop"))
        item.details = ItemDetails(sections: [ItemSection(fields: [
            ItemField(label: "website", kind: .url, value: "https://shop.com", autofillRule: .never),
            ItemField(label: "sign in with", kind: .signInWith, value: "Google", linkedItemID: google.id),
        ])], location: ItemLocation(label: "Home"))
        try await env.base.items.create(item)
        let icon = try await env.attachments.add(data: Data([7, 7]), filename: "icon.png", itemID: item.id)
        item.overview.iconAttachmentID = icon
        try await env.base.items.update(item)

        let target = try await TransferEnvironment.make()
        defer { target.remove() }
        let batch = try OnePuxImporter().importArchive(at: try await env.export())
        #expect(batch.issues.isEmpty)
        let result = try await target.writer.write(batch, to: intoOneVault ? .newVault(name: "N") : .vaultsFromFile)
        #expect(result.issues.isEmpty)
        let items = try await target.base.items.allItems()
        let shop = try #require(items.first { $0.overview.title == "Shop" })
        let newIcon = try #require(shop.overview.iconAttachmentID)
        #expect(newIcon != icon)
        #expect(try await target.attachments.decrypt(attachmentID: newIcon) == Data([7, 7]))
        #expect(shop.details.sections[0].fields[1].linkedItemID == items.first { $0.overview.title == "Google" }?.id)
        #expect(shop.overview.autofillRules == ["https://shop.com": .never])
        #expect(shop.details.location?.label == "Home")

        // Our JSON has no files, so the icon is reported and its old ID not kept.
        let json = try JSONImporter.importJSON(data: Exporters.json(vaults: [ExportedVault(vault: Vault(attributes: VaultAttributes(name: "V", description: "About")), items: [item])]))
        #expect(json.issues.count == 1)
        #expect(json.vaults[0].items[0].overview.iconAttachmentID == nil)
        #expect(json.vaults[0].attributes.description == "About")
    }

    @Test("The part other apps read holds every category's fields too")
    func publishedFormatRoundTrip() async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        let originals = everyCategory(vaultID: env.base.vault.id).filter { $0.overview.category != .document }
        let writer = OnePuxWriter(attachments: env.attachments, accountID: "a", email: "e")
        let data = try JSONSerialization.data(withJSONObject: writer.exportData([ExportedVault(vault: env.base.vault, items: originals)]))
        let batch = try OnePuxImporter().parse(jsonData: data)
        #expect(batch.issues.isEmpty)
        let copies = try #require(batch.vaults.first?.items)
        #expect(copies.count == originals.count)
        for (original, copy) in zip(originals, copies) {
            #expect(copy.overview.category == original.overview.category)
            #expect(copy.overview.title == original.overview.title)
            #expect(copy.overview.tags == original.overview.tags)
            #expect(copy.overview.urls == original.overview.urls)
            #expect(copy.details.notes == original.details.notes)
            // 1PUX keeps the password of a Password item apart, so it comes first.
            let order: (Field, Field) -> Bool = { $0.purpose == .password && $1.purpose != .password }
            let expected = original.overview.category == .password ? content(original).map { $0.sorted(by: order) } : content(original)
            #expect(content(copy) == expected, "\(original.overview.title)")
        }
    }

    // MARK: Files from 1Password

    private func makeOnePux(_ items: String, files: [(String, Data)]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).1pux")
        let archive = try Archive(url: url, accessMode: .create)
        let data = Data(#"{"accounts":[{"vaults":[{"attrs":{"name":"Personal"},"items":[\#(items)]}]}]}"#.utf8)
        for (path, payload) in [("export.data", data)] + files {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(payload.count)) { position, size in
                payload.subdata(in: Int(position)..<min(Int(position) + size, payload.count))
            }
        }
        return url
    }

    @Test("A Document's own file is attached; a missing or oversized one is reported and the rest continues")
    func documentFiles() async throws {
        func document(_ title: String, _ id: String, _ name: String) -> String {
            #"{"uuid":"\#(id)","categoryUuid":"006","overview":{"title":"\#(title)"},"details":{"documentAttributes":{"fileName":"\#(name)","documentId":"\#(id)","decryptedSize":3}}}"#
        }
        let url = try makeOnePux([document("Good", "aaa", "good.pdf"), document("Big", "bbb", "big.bin"), document("Gone", "ccc", "gone.txt"),
                                  document("Last", "ddd", "last.txt")].joined(separator: ","),
                                 files: [("files/aaa__good.pdf", Data([1, 2, 3])), ("files/bbb__big.bin", Data(count: 5000)),
                                         ("files/ddd___last.txt", Data([9])), ("files/icon.png", Data([0]))])
        defer { try? FileManager.default.removeItem(at: url) }
        let batch = try OnePuxImporter(maxAttachmentSize: 4096).importArchive(at: url)
        #expect(batch.itemCount == 4)
        #expect(batch.issues.map(\.item) == ["Big", "Gone", "Other files"])
        #expect(batch.issues[0].reason.contains("limit"))

        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        let result = try await env.writer.write(batch, to: .vault(id: env.base.vault.id))
        #expect(result.fileCount == 2)
        #expect(result.itemCount == 4)
        #expect(result.vaults.first?.isNew == false)
        let good = try #require(try await env.base.items.allItems().first { $0.overview.title == "Good" })
        let id = try #require(good.details.firstField(ofKind: .file)?.value)
        #expect(try await env.attachments.decrypt(attachmentID: id) == Data([1, 2, 3]))
    }

    @Test func websitesPurposesAndUnknownFields() throws {
        let url = try makeOnePux("""
        {"uuid":"m","categoryUuid":"110","overview":{"title":"Server","url":"https://s.com","urls":[{"label":"console","url":"https://s.com"}]},
         "details":{"sections":[{"title":"","fields":[{"title":"username","value":{"string":"root"}},{"title":"password","value":{"concealed":"pw"}},
         {"title":"weird","value":{"futureType":{"a":1}}}]}],"passwordHistory":[{"value":"x"},{"value":"y"}]}}
        """, files: [])
        defer { try? FileManager.default.removeItem(at: url) }
        let batch = try OnePuxImporter().importArchive(at: url)
        let item = try #require(batch.vaults.first?.items.first)
        #expect(item.details.firstField(withPurpose: .password)?.value == "pw")
        #expect(item.details.firstField(ofKind: .url)?.label == "console")
        #expect(batch.issues.count == 1)
        #expect(Set(item.details.passwordHistory.map(\.replacedAt)).count == 2)
    }

    @Test("A website that a text field repeats still becomes a website")
    func websiteRepeatedAsText() throws {
        let url = try makeOnePux("""
        {"uuid":"m","categoryUuid":"001","overview":{"title":"S","url":"https://s.com"},
         "details":{"sections":[{"title":"","fields":[{"title":"portal","value":{"string":"https://s.com"}}]}]}}
        """, files: [])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try OnePuxImporter().importArchive(at: url).vaults.first?.items.first?.overview.urls == ["https://s.com"])
    }

    @Test("If our exact copy is damaged, the standard part of the file is used")
    func damagedExactCopy() throws {
        let url = try makeOnePux(#"{"uuid":"m","categoryUuid":"001","overview":{"title":"S"},"details":{}}"#, files: [("passwards.json", Data("{".utf8))])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try OnePuxImporter().importArchive(at: url).itemCount == 1)
    }

    @Test("A file that can't be read is reported, and the export goes on")
    func unreadableAttachment() async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        var item = VaultItem(vaultID: env.base.vault.id, overview: ItemOverview(title: "Doc", category: .document))
        item.details = ItemDetails(sections: [ItemSection(fields: [ItemField(label: "file", kind: .file)])])
        try await env.base.items.create(item)
        let id = try await env.attachments.add(data: Data([1]), filename: "f", itemID: item.id)
        item.details.sections[0].fields[0].value = id
        try FileManager.default.removeItem(at: env.attachments.fileURL(id))
        let url = env.folder.appendingPathComponent("out.1pux")
        let result = try await OnePuxExport.write([ExportedVault(vault: env.base.vault, items: [item])], attachments: env.attachments, accountID: "a", email: "e", to: url)
        #expect(result.fileCount == 0)
        #expect(result.issues.map(\.item) == ["Doc"])
        #expect(try OnePuxImporter().importArchive(at: url).itemCount == 1)
    }

    @Test func notAnArchive() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).1pux")
        try Data("PK nonsense".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ImportError.self) { _ = try ImportSource.read(url) }
    }
}

@Suite("Import writer")
struct ImportWriterTests {
    private func linkedPair(_ prefix: String) -> ImportedVault {
        var vault = ImportedVault(attributes: VaultAttributes(name: "Work"))
        vault.items = [
            VaultItem(id: "a", vaultID: "", overview: ItemOverview(title: "\(prefix) source"), details: ItemDetails(sections: [ItemSection(fields: [
                ItemField(label: "good link", kind: .linkedItem, value: "b"),
                ItemField(label: "dead link", kind: .linkedItem, value: "zzz"),
            ])])),
            VaultItem(id: "b", vaultID: "", overview: ItemOverview(title: "\(prefix) target")),
        ]
        return vault
    }

    @Test("Links follow items to their new IDs, and same-named vaults stay apart", arguments: [false, true])
    func linksAndNames(intoOneVault: Bool) async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        // Item IDs are only unique within a vault, so both use "a" and "b".
        let batch = ImportBatch(vaults: [linkedPair("One"), linkedPair("Two"), ImportedVault(attributes: VaultAttributes(name: "Empty"))])
        let result = try await env.writer.write(batch, to: intoOneVault ? .newVault(name: "personal") : .vaultsFromFile)
        #expect(result.vaults.map(\.attributes.name) == (intoOneVault ? ["personal 2"] : ["Work", "Work 2"]))
        #expect(result.issues.filter { $0.reason.contains("dead link") }.count == 2)
        #expect(result.issues.contains { $0.item == "Empty" } == !intoOneVault)

        let items = try await env.base.items.allItems()
        for prefix in ["One", "Two"] {
            let source = try #require(items.first { $0.overview.title == "\(prefix) source" })
            let target = try #require(items.first { $0.overview.title == "\(prefix) target" })
            #expect(source.details.sections[0].fields.map(\.value) == [target.id])
            #expect(source.vaultID == target.vaultID)
        }
        #expect(try await env.base.vaults.allVaults().count == (intoOneVault ? 2 : 3))
    }

    @Test("Several vaults put into an existing one are one result, under that vault's name")
    func intoExistingVault() async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        var second = linkedPair("Two")
        second.items.append(VaultItem(id: "only here", vaultID: "", overview: ItemOverview(title: "Far target")))
        var first = linkedPair("One")
        first.items[0].details.sections[0].fields[1] = ItemField(label: "far link", kind: .linkedItem, value: "only here")
        let result = try await env.writer.write(ImportBatch(vaults: [first, second]), to: .vault(id: env.base.vault.id))
        #expect(result.vaults.map(\.attributes.name) == ["Personal"])
        #expect(result.vaults.map(\.id) == [env.base.vault.id])
        #expect(result.itemCount == 5)
        let items = try await env.base.items.allItems()
        for prefix in ["One", "Two"] {
            let source = try #require(items.first { $0.overview.title == "\(prefix) source" })
            #expect(source.details.sections[0].fields[0].value == items.first { $0.overview.title == "\(prefix) target" }?.id)
        }
        let far = try #require(items.first { $0.overview.title == "Far target" })
        #expect(items.first { $0.overview.title == "One source" }?.details.sections[0].fields.last?.value == far.id)
    }

    @Test func missingVault() async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        await #expect(throws: ImportError.vaultMissing) {
            _ = try await env.writer.write(ImportBatch(vaults: [linkedPair("One")]), to: .vault(id: "gone"))
        }
    }

    private func batchWithFile(in env: TransferEnvironment) async throws -> ImportBatch {
        var item = VaultItem(vaultID: env.base.vault.id, overview: ItemOverview(title: "Doc", category: .document))
        item.details = ItemDetails(sections: [ItemSection(fields: [ItemField(label: "file", kind: .file)])])
        try await env.base.items.create(item)
        item.details.sections[0].fields[0].value = try await env.attachments.add(data: Data([1, 2]), filename: "f", itemID: item.id)
        try await env.base.items.update(item)
        return try OnePuxImporter().importArchive(at: try await env.export())
    }

    @Test("A cancelled or failed import leaves nothing behind")
    func allOrNothing() async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        let batch = try await batchWithFile(in: env)
        let filesBefore = try env.storedFiles()
        func expectUnchanged() async throws {
            #expect(try await env.base.items.allItems().count == 1)
            #expect(try await env.base.vaults.allVaults().count == 1)
            #expect(try env.storedFiles() == filesBefore)
        }

        // Cancelled during the last item, after its file was encrypted.
        let writer = env.writer
        let task = Task { try await writer.write(batch, to: .vaultsFromFile) { _ in withUnsafeCurrentTask { $0?.cancel() } } }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: writer.stagingDirectory.path))
        try await expectUnchanged()

        // The files can't be moved into place: the rows must not stay either.
        let broken = try AttachmentStore(database: env.base.database, keyStore: env.base.keyStore, directory: env.folder.appendingPathComponent("Gone"))
        try FileManager.default.removeItem(at: broken.directory)
        await #expect(throws: (any Error).self) {
            _ = try await ImportWriter(vaults: env.base.vaults, attachments: broken).write(batch, to: .vaultsFromFile)
        }
        try await expectUnchanged()
    }

    @Test func lockingStopsAnImport() async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        let batch = try await batchWithFile(in: env)
        let key = try #require(await env.base.keyStore.masterKey)
        await env.base.keyStore.lock()
        await #expect(throws: ImportError.locked) { _ = try await env.writer.write(batch, to: .vaultsFromFile) }
        await env.base.keyStore.setMasterKey(key)
        #expect(try await env.base.items.allItems().count == 1)
    }

    @Test("An attachment ID in an untrusted file never reaches the vault")
    func foreignAttachmentIDsAreDropped() async throws {
        let env = try await TransferEnvironment.make()
        defer { env.remove() }
        let json = try Exporters.json(vaults: [ExportedVault(vault: env.base.vault, items: [
            VaultItem(vaultID: "v", overview: ItemOverview(title: "Doc"), details: ItemDetails(sections: [ItemSection(fields: [
                ItemField(label: "file", kind: .file, value: "some-id"), ItemField(label: "empty", kind: .file),
            ])])),
        ])], fileNames: ["some-id": "x.pdf"])
        let batch = try JSONImporter.importJSON(data: json)
        #expect(batch.issues.map(\.item) == ["Doc"])
        #expect(batch.issues[0].reason.contains("x.pdf"))
        #expect(batch.vaults[0].items[0].details.sections[0].fields.map(\.label) == ["empty"])
    }
}

@Suite("JSON import")
struct JSONImportTests {
    @Test func bitwarden() throws {
        let json = """
        {"encrypted":false,"folders":[{"id":"f1","name":"Work"}],"items":[
          {"id":"1","folderId":"f1","type":1,"name":"Mail","notes":null,"favorite":true,"creationDate":"2020-01-02T03:04:05.678Z","revisionDate":"2021-01-02T03:04:05Z",
           "fields":[{"name":"pin","value":"99","type":1},{"name":"on","value":"true","type":2},{"name":"l","value":null,"type":3,"linkedId":100}],
           "login":{"uris":[{"match":null,"uri":"https://a.com"},{"uri":"https://b.com"}],"username":"me","password":" pw ","totp":"ABC","fido2Credentials":[{}]},
           "passwordHistory":[{"lastUsedDate":"2020-05-05T00:00:00.000Z","password":"old"}]},
          {"id":"2","type":2,"name":"Note","notes":"text","secureNote":{"type":0}},
          {"id":"3","type":3,"name":"Visa","card":{"cardholderName":"M","brand":"Visa","number":"4111","expMonth":"3","expYear":"2030","code":"123"}},
          {"id":"4","type":4,"name":"Me","identity":{"firstName":"M","lastName":"T","address1":"1 St","city":"TA","ssn":"1"},"deletedDate":"2024-01-01T00:00:00Z"},
          {"id":"5","type":5,"name":"Key","sshKey":{"privateKey":"PEM","publicKey":"pub","keyFingerprint":"fp"}}
        ]}
        """
        let batch = try JSONImporter.importJSON(data: Data(json.utf8))
        let items = try #require(batch.vaults.first?.items)
        #expect(items.map(\.overview.category) == [.login, .secureNote, .creditCard, .identity, .sshKey])
        #expect(items[0].overview.tags == ["Work"])
        #expect(items[0].details.firstField(withPurpose: .password)?.value == " pw ")
        #expect(items[0].details.sections[0].fields.filter { $0.kind == .url }.count == 2)
        #expect(items[0].details.sections[1].fields.map(\.kind) == [.concealed, .text])
        #expect(items[0].details.passwordHistory.first?.value == "old")
        #expect(items[0].createdAt < items[0].updatedAt)
        #expect(items[2].details.firstField(ofKind: .monthYear)?.value == "2030-03")
        // Not the date in the file: more than 30 days ago would be erased at the next launch.
        #expect(try #require(items[3].trashedAt) > Date().addingTimeInterval(-60))
        #expect(batch.issues.map(\.item) == ["Mail", "Me"]) // a passkey, and one that was deleted
    }

    @Test func byteOrderMark() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        try (Data([0xEF, 0xBB, 0xBF]) + Data(#"{"encrypted":false,"items":[{"type":2,"name":"N","notes":"x"}]}"#.utf8)).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        guard case .batch(let batch) = try ImportSource.read(url) else { Issue.record("not read as JSON"); return }
        #expect(batch.itemCount == 1)
    }

    @Test func protectedAndForeignFiles() {
        #expect(throws: ImportError.encryptedExport) { _ = try JSONImporter.importJSON(data: Data(#"{"encrypted":true,"data":"x"}"#.utf8)) }
        #expect(throws: ImportError.unknownFormat) { _ = try JSONImporter.importJSON(data: Data(#"{"a":1}"#.utf8)) }
        #expect(throws: ImportError.malformed) { _ = try JSONImporter.importJSON(data: Data("{".utf8)) }
    }

    /// The first version of our JSON had no fractions of a second and no vault icon.
    @Test func olderExportAndDamagedItem() throws {
        let json = """
        {"format":"passwards-export","version":1,"exportedAt":"2026-01-01T00:00:00Z","vaults":[{"name":"Home","items":[
          {"id":"1","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z","details":{"sections":[],"notes":"n","passwordHistory":[]},
           "overview":{"title":"A","subtitle":"","urls":[],"tags":[],"isFavorite":false,"isArchived":false,"category":"login","hasOTP":false,"watchtowerExclusions":[]}},
          {"id":"2"}]}]}
        """
        let batch = try JSONImporter.importJSON(data: Data(json.utf8))
        #expect(batch.vaults.first?.name == "Home")
        #expect(batch.itemCount == 1)
        #expect(batch.skippedItems == 1)
    }
}
