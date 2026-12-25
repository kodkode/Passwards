import Foundation
import GRDB
import Testing
@testable import PasswardsCore
@testable import PasswardsOrchestration

@Suite("Import and export")
struct VaultTransferTests {
    private struct Env {
        let database: AppDatabase, keys: KeyStore, vaults: VaultRepository, items: ItemRepository, folder: URL, transfer: VaultTransfer
    }

    private func makeEnv() async throws -> Env {
        let db = try AppDatabase.inMemory(), keys = KeyStore()
        let account = try AccountCrypto.createAccount(email: "t@example.com", password: "pw", iterations: 1000)
        await keys.setMasterKey(account.masterKey)
        let vaults = VaultRepository(database: db, keyStore: keys)
        try await vaults.saveAccount(account.record)
        try await vaults.createVault(attributes: VaultAttributes(name: "Personal"))
        let items = ItemRepository(database: db, keyStore: keys)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vt-\(UUID().uuidString)")
        let attachments = try AttachmentStore(database: db, keyStore: keys, directory: folder.appendingPathComponent("Attachments"))
        return Env(database: db, keys: keys, vaults: vaults, items: items, folder: folder, transfer: VaultTransfer(vaults: vaults, items: items, attachments: attachments))
    }

    private let csv = "Title,URL,Username,Password\nBank,https://bank.com,me,=secret\nMail,https://mail.com,you,pw"

    private func importCSV(_ env: Env, tag: String? = nil) async throws -> ImportWriter.Result {
        let url = env.folder.appendingPathComponent("in.csv")
        try Data(csv.utf8).write(to: url)
        guard case .table(let table) = try await VaultTransfer.read(url) else { throw ImportError.unknownFormat }
        let batch = await VaultTransfer.batch(from: table, columns: CSVImporter.columns(for: table.headers), vaultName: "Chrome")
        return try await env.transfer.add(batch, to: .newVault(name: "Chrome"), tag: tag)
    }

    @Test func importedItemsGetTheirListDetailsAndTag() async throws {
        let env = try await makeEnv()
        defer { try? FileManager.default.removeItem(at: env.folder) }
        let result = try await importCSV(env, tag: "Imported")
        #expect(result.itemCount == 2)
        let bank = try #require(try await env.items.allSummaries().first { $0.overview.title == "Bank" })
        #expect(bank.overview.subtitle == "me")
        #expect(bank.overview.urls == ["https://bank.com"])
        #expect(bank.overview.strengthBucket != nil)
        #expect(bank.overview.tags == ["Imported"])
    }

    @Test("Every format exports only the chosen vault, skips deleted items and reads back", arguments: ExportFormat.allCases)
    func exports(format: ExportFormat) async throws {
        let env = try await makeEnv()
        defer { try? FileManager.default.removeItem(at: env.folder) }
        let chrome = try #require(try await importCSV(env).vaults.first).id
        let personal = try #require(try await env.vaults.allVaults().first { $0.attributes.name == "Personal" }).id
        try await env.items.create(VaultItem(vaultID: personal, overview: ItemOverview(title: "Elsewhere")))
        try await env.items.create(VaultItem(vaultID: chrome, overview: ItemOverview(title: "Note", category: .secureNote)))
        try await env.items.create(VaultItem(vaultID: chrome, overview: ItemOverview(title: "Deleted"), trashedAt: Date()))

        let url = env.folder.appendingPathComponent("out.\(format.fileExtension)")
        try Data("older file".utf8).write(to: url)
        let result = try await env.transfer.export(format, vaultID: chrome, accountID: "a", email: "e", to: url)
        #expect(result.itemCount == (format == .csv ? 2 : 3))
        #expect(result.leftOut == (format == .csv ? 1 : 0))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)

        let titles: [String]
        switch try await VaultTransfer.read(url) {
        case .batch(let batch): titles = batch.vaults.flatMap(\.items).map(\.overview.title)
        case .table(let table): titles = CSVImporter().items(from: table, columns: CSVImporter.columns(for: table.headers)).items.map(\.overview.title)
        }
        #expect(titles.sorted() == (format == .csv ? ["Bank", "Mail"] : ["Bank", "Mail", "Note"]))

        let plan = try await env.transfer.plan(format, vaultID: chrome)
        #expect(plan.itemCount == result.itemCount)
        #expect(plan.formulaTitles == (format == .csv ? ["Bank"] : []))
    }

    @Test("Nothing is written once locked", arguments: ExportFormat.allCases)
    func lockedExport(format: ExportFormat) async throws {
        let env = try await makeEnv()
        defer { try? FileManager.default.removeItem(at: env.folder) }
        _ = try await importCSV(env)
        await env.keys.lock()
        let url = env.folder.appendingPathComponent("out.\(format.fileExtension)")
        await #expect(throws: (any Error).self) {
            _ = try await env.transfer.export(format, vaultID: nil, accountID: "a", email: "e", to: url)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("An item that can't be read is left out of an export and named as missing")
    func exportWithUnreadableItem() async throws {
        let env = try await makeEnv()
        defer { try? FileManager.default.removeItem(at: env.folder) }
        _ = try await importCSV(env)
        let bad = try #require(try await env.items.allSummaries().first { $0.overview.title == "Mail" })
        try await env.database.writer.write {
            try $0.execute(sql: "UPDATE item SET encDetails = x'00' WHERE id = ?", arguments: [bad.id])
        }
        let url = env.folder.appendingPathComponent("out.json")
        let result = try await env.transfer.export(.json, vaultID: nil, accountID: "a", email: "e", to: url)
        #expect(result.itemCount == 1)
        #expect(result.issues.count == 1)
    }
}
