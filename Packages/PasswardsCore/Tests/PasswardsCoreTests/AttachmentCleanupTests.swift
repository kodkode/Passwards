import CloudKit
import Foundation
import GRDB
import ImageIO
import Testing
@testable import PasswardsCore

/// Test helpers shared by the suites about deleting and changing items.
extension TestEnvironment {
    var attachments: AttachmentStore { get throws { try AttachmentStore(database: database, keyStore: keyStore) } }
    /// Can't reach CloudKit: whatever it would fetch counts as not fetched.
    var engine: SyncEngine { SyncEngine(database: database, containerIdentifier: "iCloud.test", fetchAccount: { nil }) }

    func tombstones() async throws -> Set<String> {
        try await database.writer.read { try Set(String.fetchAll($0, sql: "SELECT recordName FROM tombstone")) }
    }
    func row(_ itemID: String) async throws -> ItemRecord? {
        try await database.writer.read { try ItemRecord.fetchOne($0, key: itemID) }
    }
    func attachmentState(_ id: String) async throws -> String? {
        try await database.writer.read { try AttachmentRecord.fetchOne($0, key: id)?.syncState }
    }
    func hasFile(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: database.attachmentsDirectory.appendingPathComponent(id).path)
    }
    func markAllSynced() async throws {
        try await database.writer.write { db in
            for table in ["vault", "item", "attachment"] { try db.execute(sql: "UPDATE \(table) SET syncState = 'synced'") }
        }
    }
    /// An item with one attached file.
    func itemWithFile(_ contents: String = "scan", vaultID: String? = nil) async throws -> (item: VaultItem, fileID: String) {
        let field = ItemField(label: "Scan", kind: .file)
        let item = try await items.create(
            VaultItem(vaultID: vaultID ?? vault.id, overview: ItemOverview(title: "Passport"),
                      details: ItemDetails(sections: [ItemSection(fields: [field])])),
            files: [field.id: .init(filename: "scan.pdf", data: Data(contents.utf8))])
        return (item, item.details.sections[0].fields[0].value)
    }
    /// The record another device would send for this item.
    func incoming(_ itemID: String, vaultID: String? = nil, updatedAt: Date? = nil) async throws -> CKRecord {
        let record = try #require(await engine.buildRecord(recordName: "item-\(itemID)"))
        if let vaultID { record["vaultId"] = vaultID }
        if let updatedAt { record["updatedAt"] = updatedAt }
        return record
    }
}

@Suite("Attachment cleanup")
struct AttachmentCleanupTests {
    private func removingFile(from item: VaultItem) -> VaultItem {
        var edited = item
        edited.details.sections[0].fields[0].value = ""
        return edited
    }

    @Test("Deleting an item for good removes its files here and in iCloud", arguments: ["delete", "empty", "purge"])
    func permanentDeletion(how: String) async throws {
        let env = try await TestEnvironment.make()
        let (item, file) = try await env.itemWithFile()
        #expect(env.hasFile(file))
        switch how {
        case "delete": try await env.items.deletePermanently(itemID: item.id)
        case "empty":
            try await env.items.moveToTrash(itemID: item.id)
            try await env.items.emptyTrash()
        default:
            try await env.items.moveToTrash(itemID: item.id)
            await env.keyStore.lock() // the launch-time purge runs while locked
            try await env.items.purgeTrash(olderThanDays: -1)
        }
        #expect(!env.hasFile(file))
        #expect(try await env.tombstones() == ["item-\(item.id)", "attach-\(file)"])
        #expect(try await env.attachmentState(file) == nil)
    }

    @Test("A removed file leaves iCloud but stays here while the history can restore it")
    func removedFileKeptForHistory() async throws {
        let env = try await TestEnvironment.make()
        let (item, file) = try await env.itemWithFile()
        try await env.items.update(removingFile(from: item))
        #expect(try await env.tombstones() == ["attach-\(file)"])
        #expect(await env.engine.buildRecord(recordName: "attach-\(file)") == nil)

        #expect(try await env.attachments.removeDropped() == false)
        #expect(env.hasFile(file))

        let version = try #require(try await env.items.versions(itemID: item.id).first)
        try await env.items.restoreVersion(version, itemID: item.id)
        #expect(try await env.attachmentState(file) == "pending")
        #expect(try await env.tombstones().isEmpty)
        #expect(try await env.attachments.decrypt(attachmentID: file) == Data("scan".utf8))
    }

    @Test("Once nothing refers to it any more, a removed file is deleted")
    func unreferencedFileDeleted() async throws {
        let env = try await TestEnvironment.make()
        let (item, file) = try await env.itemWithFile()
        let drafts = DraftStore(database: env.database, keyStore: env.keyStore)
        try await drafts.save(EditorDraft(item: item, base: nil))
        try await env.items.update(removingFile(from: item))
        try await env.database.writer.write { try $0.execute(sql: "DELETE FROM itemVersion") }

        _ = try await env.attachments.removeDropped()
        #expect(env.hasFile(file), "the unsaved edit still has it")

        try await drafts.clear()
        _ = try await env.attachments.removeDropped()
        #expect(!env.hasFile(file))
        #expect(try await env.attachmentState(file) == nil)
    }

    @Test("Nothing is removed while locked or when the history can't be read")
    func unreadableKeepsFiles() async throws {
        let env = try await TestEnvironment.make()
        let (item, file) = try await env.itemWithFile()
        try await env.items.update(removingFile(from: item))
        try await env.database.writer.write { try $0.execute(sql: "UPDATE itemVersion SET encDetails = X'00'") }
        _ = try await env.attachments.removeDropped()
        #expect(env.hasFile(file))
        await env.keyStore.lock()
        await #expect(throws: (any Error).self) { try await env.attachments.removeDropped() }
        #expect(env.hasFile(file))
    }

    @Test("Another device removing a file doesn't take it from an item that still uses it")
    func remoteDeletionOfUsedFile() async throws {
        let env = try await TestEnvironment.make()
        let (_, file) = try await env.itemWithFile()
        try await env.markAllSynced()
        let engine = env.engine
        await engine.applyRemoteDeletion(engine.recordID("attach-\(file)"))
        #expect(env.hasFile(file))
        #expect(try await env.attachments.removeDropped() == true) // to be uploaded again
        #expect(try await env.attachmentState(file) == "pending")
    }

    @Test("An item deleted on another device takes its files along, unless it has unsent changes")
    func remoteItemDeletion() async throws {
        let env = try await TestEnvironment.make()
        let (item, file) = try await env.itemWithFile()
        let (edited, editedFile) = try await env.itemWithFile()
        try await env.markAllSynced()
        try await env.items.setFavorite(true, itemIDs: [edited.id])
        let engine = env.engine
        for id in [item.id, edited.id] { await engine.applyRemoteDeletion(engine.recordID("item-\(id)")) }
        #expect(try await env.row(item.id) == nil)
        #expect(!env.hasFile(file))
        #expect(try await env.row(edited.id)?.syncState == "pending")
        #expect(env.hasFile(editedFile))
        #expect(try await env.tombstones() == ["attach-\(file)"])
    }

    @Test("An item in the trash here goes when another device deletes it, even with unsent changes")
    func remoteDeletionOfTrashedItem() async throws {
        let env = try await TestEnvironment.make()
        let (item, file) = try await env.itemWithFile()
        try await env.markAllSynced()
        try await env.items.moveToTrash(itemID: item.id)
        let engine = env.engine
        await engine.applyRemoteDeletion(engine.recordID("item-\(item.id)"))
        #expect(try await env.row(item.id) == nil)
        #expect(!env.hasFile(file))
    }

    @Test("The sweep removes only old files that nothing points to")
    func sweep() async throws {
        let env = try await TestEnvironment.make()
        let store = try env.attachments
        let (item, kept) = try await env.itemWithFile()
        let abandoned = try await store.add(data: Data("a".utf8), filename: "a", itemID: item.id)
        let orphan = UUID().uuidString, recent = UUID().uuidString
        for id in [orphan, recent] { try Data("x".utf8).write(to: store.fileURL(id)) }
        let other = store.directory.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: other)
        let old = Date().addingTimeInterval(-2 * 86_400)
        for url in [kept, abandoned, orphan].map(store.fileURL) + [other] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }

        let drafts = DraftStore(database: env.database, keyStore: env.keyStore)
        try await drafts.save(EditorDraft(item: item, base: nil))
        try await store.collectGarbage()
        #expect(env.hasFile(abandoned), "an unsaved edit may refer to it")
        #expect(!env.hasFile(orphan))

        try await drafts.clear()
        try await store.collectGarbage()
        #expect(!env.hasFile(abandoned))
        #expect(env.hasFile(kept) && env.hasFile(recent))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test("A file isn't uploaded until an item refers to it")
    func uploadsOnlyUsedFiles() async throws {
        let env = try await TestEnvironment.make()
        let item = try await env.items.create(VaultItem(vaultID: env.vault.id))
        let id = try await env.attachments.add(data: Data("x".utf8), filename: "x", itemID: item.id)
        #expect(await env.engine.buildRecord(recordName: "attach-\(id)") == nil)
        var edited = item
        edited.details.sections = [ItemSection(fields: [ItemField(label: "x", kind: .file, value: id)])]
        try await env.items.update(edited)
        #expect(await env.engine.buildRecord(recordName: "attach-\(id)") != nil)
    }

    @Test("An item's icon image is stored small, as an attachment")
    func iconImage() async throws {
        let env = try await TestEnvironment.make()
        let item = try await env.items.create(VaultItem(vaultID: env.vault.id))
        let store = try env.attachments
        let context = try #require(CGContext(
            data: nil, width: 1000, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)

        var overview = item.overview
        overview.iconAttachmentID = try await store.addIcon(imageData: png as Data, itemID: item.id)
        try await env.items.updateOverview(overview, itemID: item.id)
        #expect(try await env.attachmentState(overview.iconAttachmentID!) == "pending")
        let icon = try #require(await store.icon(for: overview))
        let source = try #require(CGImageSourceCreateWithData(icon as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 256)

        try await env.items.updateOverview(item.overview, itemID: item.id)
        #expect(try await env.tombstones() == ["attach-\(overview.iconAttachmentID!)"])
        await #expect(throws: AttachmentStore.AttachmentError.self) {
            try await store.addIcon(imageData: Data("no picture".utf8), itemID: item.id)
        }
    }

    /// So whoever looks inside a transaction, as a restore does, knows that a file without
    /// a row isn't just being added.
    @Test("A new file is there only together with its row", arguments: [true, false])
    func fileComesWithRow(isNewItem: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("new-file-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let env = try await TestEnvironment.make(in: folder)
        let (item, _) = try await env.itemWithFile()
        let directory = env.database.attachmentsDirectory, store = try env.attachments
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() }
        let before = try names()
        let start = AsyncStream<Void>.makeStream()
        let adding = Task {
            for await _ in start.stream { break }
            if isNewItem { _ = try await env.itemWithFile("new") } else { try await store.add(data: Data("new".utf8), filename: "a", itemID: item.id) }
        }
        try await env.database.writer.write { _ in
            start.continuation.finish()
            Thread.sleep(forTimeInterval: 0.3) // long enough for everything up to the row
            let now = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            #expect(now == before)
        }
        try await adding.value
        #expect(try names().count == before.count + 1)
    }
}
