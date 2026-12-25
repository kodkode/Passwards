import CryptoKit
import Foundation
import GRDB
import Testing
@testable import PasswardsCore

/// One bad row, date or number must never keep the rest of the vault from loading.
@Suite("Damaged data")
struct DamagedDataTests {
    private func item(_ title: String, _ env: TestEnvironment) async throws -> VaultItem {
        try await env.items.create(VaultItem(vaultID: env.vault.id, overview: ItemOverview(title: title, tags: ["old"])))
    }

    @Test("Impossible dates in an imported file become the import time", arguments: [1_700_000_000_000, 316_516_204_800, 1e300, -5])
    func importedDates(number: Double) async throws {
        let env = try await TestEnvironment.make()
        _ = try await item("Good", env)
        let json = """
        {"accounts":[{"vaults":[{"attrs":{"name":"V"},"items":[{"uuid":"a","categoryUuid":"001","createdAt":\(number),"updatedAt":\(number),
        "overview":{"title":"Odd"},"details":{"passwordHistory":[{"value":"x","time":\(number)}]}}]}]}]}
        """
        let batch = try OnePuxImporter().parse(jsonData: Data(json.utf8))
        _ = try await ImportWriter(vaults: env.vaults, attachments: env.attachments).write(batch, to: .vaultsFromFile)
        let odd = try #require(try await env.items.allItems().first { $0.overview.title == "Odd" })
        let sane = Date(timeIntervalSince1970: 316_000_000)...Date(timeIntervalSince1970: 2_000_000_000)
        #expect(sane.contains(odd.createdAt) && sane.contains(odd.updatedAt))
        #expect(odd.details.passwordHistory.allSatisfy { sane.contains($0.replacedAt) })
    }

    @Test("Milliseconds are read as such")
    func milliseconds() {
        #expect(StoredDate.fromTimestamp(1_700_000_000_000) == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(StoredDate.fromTimestamp(1_700_000_000) == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(StoredDate.fromTimestamp(1e300) == nil && StoredDate.checked(Date(timeIntervalSince1970: .nan)) == nil)
    }

    @Test("A vault that already holds such dates opens again, and nothing in it is purged")
    func storedDates() async throws {
        let env = try await TestEnvironment.make()
        let bad = try await item("Bad", env)
        _ = try await item("Good", env)
        for text in ["55840-11-08 22:13:20.000", ""] {
            try await env.database.writer.write { db in
                try db.execute(sql: "UPDATE item SET createdAt = ?, updatedAt = ?, trashedAt = ? WHERE id = ?", arguments: [text, text, text, bad.id])
                try db.execute(sql: "UPDATE vault SET createdAt = ?, updatedAt = ?", arguments: [text, text])
            }
            #expect(try await env.items.allItems().count == 2)
            #expect(try await env.vaults.allVaults().count == 1)
            try await env.items.purgeTrash()
            #expect(try await env.items.allItems().count == 2)
        }
        try await env.items.restoreFromTrash(itemIDs: [bad.id])
        try await env.vaults.updateVaultAttributes(VaultAttributes(name: "New"), vaultID: env.vault.id)
        let stored = try #require(try await env.row(bad.id))
        #expect(stored.trashedAt == nil && abs(stored.updatedAt.timeIntervalSinceNow) < 5)
    }

    private func damage(_ column: String, of id: String, _ env: TestEnvironment) async throws {
        try await env.database.writer.write {
            try $0.execute(sql: "UPDATE item SET \(column) = ? WHERE id = ?", arguments: [Data(repeating: 7, count: 60), id])
        }
    }

    @Test("Items that can't be read are left out, reported and left alone", arguments: ["encItemKey", "encOverview", "encDetails"])
    func unreadableItem(column: String) async throws {
        let env = try await TestEnvironment.make()
        let bad = try await item("Bad", env), good = try await item("Good", env)
        try await damage(column, of: bad.id, env)
        let before = try #require(try await env.row(bad.id))

        let read = try await env.items.readItems()
        #expect(read.values.map(\.id) == [good.id])
        #expect(read.unreadable == [bad.id: env.vault.id])
        #expect(try await env.items.readSummaries().values.count == (column == "encDetails" ? 2 : 1))

        #expect(try await env.items.renameTag("old", to: "new").contains(good.id))
        if column != "encDetails" {
            let after = try #require(try await env.row(bad.id))
            #expect(after.encOverview == before.encOverview && after.updatedAt == before.updatedAt)
        }
        await #expect(throws: (any Error).self) { try await env.items.item(id: bad.id) }

        // Locked isn't the same as damaged.
        await env.keyStore.lock()
        await #expect(throws: CryptoError.self) { try await env.items.readItems() }
    }

    @Test("A vault whose name can't be read is still shown, and one damaged version doesn't hide the others")
    func unreadableVaultAndVersion() async throws {
        let env = try await TestEnvironment.make()
        var item = try await item("A", env)
        for notes in ["1", "2"] {
            item.details.notes = notes
            try await env.items.update(item)
        }
        try await env.database.writer.write { db in
            try db.execute(sql: "UPDATE vault SET encAttributes = ?", arguments: [Data(count: 40)])
            try db.execute(sql: "UPDATE itemVersion SET encDetails = ? WHERE versionNumber = 1", arguments: [Data(count: 40)])
        }
        #expect(try await env.vaults.allVaults().map(\.id) == [env.vault.id])
        #expect(try await env.items.versions(itemID: item.id).map(\.versionNumber) == [2])
    }

    @Test("An impossible iteration count is refused instead of crashing", arguments: [-1, 0, 10_000_001, Int.max])
    func iterations(count: Int) throws {
        #expect(throws: CryptoError.self) {
            _ = try KeyDerivation.pbkdf2SHA256(password: Data("a".utf8), salt: Data(count: 16), iterations: count, outputByteCount: 32)
        }
        let account = AccountRecord(
            id: "A", email: "a@b.c", kdfSalt: Data(count: 16), kdfIterations: count, encMasterKey: Data(count: 60), createdAt: Date())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let file = try encoder.encode(BackupFile(version: 1, createdAt: Date(), account: account, sealedContents: Data()))
        #expect(throws: BackupError.self) { _ = try BackupArchive.decode(file) }
        let record = RecordCoder.record(for: account, recordID: .init(recordName: "account"))
        #expect(RecordCoder.accountKeyRecord(from: record) == nil)
    }

    @Test("A backup can't write outside the attachments folder", arguments: ["../x", "../2password.sqlite", "x"])
    func craftedBackup(name: String) async throws {
        let env = try await TestEnvironment.make()
        let (_, file) = try await env.itemWithFile()
        let directory = env.database.attachmentsDirectory
        let store = BackupStore(database: env.database, attachmentsDirectory: directory)
        let (account, contents, _) = try await store.collect()
        let row = try #require(contents.attachments.first)

        var withRow = contents, withoutRow = contents, strayFile = contents
        withRow.attachmentFiles[name] = Data("evil".utf8)
        withRow.attachments.append(AttachmentRecord(id: name, itemId: row.itemId, encMetadata: Data(), fileSize: 4, syncState: "pending"))
        withoutRow.attachmentFiles[name] = Data("evil".utf8)
        strayFile.attachmentFiles[UUID().uuidString] = Data("evil".utf8)
        for crafted in [withRow, withoutRow, strayFile] {
            await #expect(throws: BackupError.self) { try await store.restore(account: account, contents: crafted) }
        }
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).standardizedFileURL.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [file])
        #expect(try await env.items.allItems().count == 1)
    }

    @Test("A backup says which attached files it couldn't read")
    func backupWithoutAFile() async throws {
        let env = try await TestEnvironment.make()
        let (item, file) = try await env.itemWithFile()
        let store = BackupStore(database: env.database, attachmentsDirectory: env.database.attachmentsDirectory)
        #expect(try await store.collect().missingFiles.isEmpty)
        try FileManager.default.removeItem(at: env.attachments.fileURL(file))
        #expect(try await store.collect().missingFiles.map(\.itemId) == [item.id])
        // One the item no longer uses isn't missed.
        try await env.database.writer.write { try $0.execute(sql: "UPDATE attachment SET syncState = 'dropped'") }
        #expect(try await store.collect().missingFiles.isEmpty)
    }
}
