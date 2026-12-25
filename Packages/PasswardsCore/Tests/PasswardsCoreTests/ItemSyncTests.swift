import Testing
import Foundation
import CloudKit
import GRDB
@testable import PasswardsCore

/// Item changes made while an earlier version is uploading. Exercises the engine's
/// record handling directly; no CloudKit calls are made.
@Suite("Item sync")
struct ItemSyncTests {
    enum Change: CaseIterable { case details, overview, trash, move }

    private struct Device {
        let env: TestEnvironment
        let engine: SyncEngine
        let item: VaultItem

        func row() async throws -> ItemRecord {
            try #require(try await env.database.writer.read { try ItemRecord.fetchOne($0, key: item.id) })
        }
        func outgoing() async throws -> CKRecord {
            try #require(await engine.buildRecord(recordName: "item-\(item.id)"))
        }
        func apply(_ change: Change) async throws {
            var edited = item
            edited.overview.title = "Edited"
            edited.details.notes = "Edited"
            switch change {
            case .details: try await env.items.update(edited)
            case .overview: try await env.items.updateOverview(edited.overview, itemID: item.id)
            case .trash: try await env.items.moveToTrash(itemID: item.id)
            case .move:
                let other = try await env.vaults.createVault(attributes: VaultAttributes(name: "Other"))
                try await env.items.move(itemID: item.id, toVault: other.id)
            }
        }
    }

    private func device() async throws -> Device {
        let env = try await TestEnvironment.make()
        let item = try await env.items.create(VaultItem(vaultID: env.vault.id, overview: ItemOverview(title: "First")))
        return Device(
            env: env, engine: SyncEngine(database: env.database, containerIdentifier: "iCloud.test"), item: item)
    }

    @Test("A change made during an upload stays pending until it is sent too", arguments: Change.allCases)
    func changeDuringUpload(change: Change) async throws {
        let device = try await device()
        let inFlight = try await device.outgoing()
        try await Task.sleep(for: .milliseconds(5)) // an upload takes longer than the stored date precision
        try await device.apply(change)

        await device.engine.markSynced(inFlight)
        #expect(try await device.row().syncState == "pending")

        await device.engine.markSynced(try await device.outgoing())
        #expect(try await device.row().syncState == "synced")
    }

    @Test("An unchanged item is marked synced and keeps the server's version tag")
    func unchangedItem() async throws {
        let device = try await device()
        let sent = try await device.outgoing()
        await device.engine.markSynced(sent)
        let row = try await device.row()
        #expect(row.syncState == "synced")
        // So the next edit updates the server's record instead of conflicting.
        #expect(row.ckSystemFields == RecordCoder.archiveSystemFields(sent))
    }

    @Test("Dates that lose sub-millisecond precision on the server still match")
    func roundedDate() async throws {
        let device = try await device()
        let sent = try await device.outgoing()
        let date = try #require(sent["updatedAt"] as? Date)
        sent["updatedAt"] = date.addingTimeInterval(0.0002)
        await device.engine.markSynced(sent)
        #expect(try await device.row().syncState == "synced")
    }

    @Test("An item deleted during its upload doesn't come back")
    func deletedDuringUpload() async throws {
        let device = try await device()
        let inFlight = try await device.outgoing()
        try await device.env.items.deletePermanently(itemID: device.item.id)
        await device.engine.markSynced(inFlight)
        let (items, tombstones) = try await device.env.database.writer.read {
            (try ItemRecord.fetchCount($0), try String.fetchAll($0, sql: "SELECT recordName FROM tombstone"))
        }
        #expect(items == 0)
        #expect(tombstones == ["item-\(device.item.id)"])
    }

    @Test("A record gone from the server is re-created, not updated")
    func forgetsEtag() async throws {
        let device = try await device()
        let sent = try await device.outgoing()
        await device.engine.markSynced(sent)
        await device.engine.forgetEtag(sent.recordID)
        #expect(try await device.row().ckSystemFields == nil)
    }

    @Test("A pending edit beats the server's older copy and retries on its version tag")
    func editSurvivesConflict() async throws {
        let device = try await device()
        let server = try await device.outgoing()
        try await Task.sleep(for: .milliseconds(5))
        try await device.apply(.details)
        #expect(try await device.row().ckSystemFields == nil)

        await device.engine.applyRemoteRecord(server)

        #expect(try await device.env.items.allSummaries().first?.overview.title == "Edited")
        #expect(try await device.row().syncState == "pending")
        #expect(try await device.row().ckSystemFields == RecordCoder.archiveSystemFields(server))
    }
}
