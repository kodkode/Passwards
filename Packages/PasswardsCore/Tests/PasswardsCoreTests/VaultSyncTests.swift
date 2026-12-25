import Testing
import Foundation
import CloudKit
import GRDB
@testable import PasswardsCore

/// Vault renames against CloudKit's copy. Exercises the engine's record handling
/// directly; no CloudKit calls are made.
@Suite("Vault sync")
struct VaultSyncTests {
    private struct Device {
        let repo: VaultRepository
        let engine: SyncEngine
        let vaultID: String
        var recordName: String { "vault-\(vaultID)" }

        func rename(_ name: String) async throws {
            try await repo.updateVaultAttributes(VaultAttributes(name: name), vaultID: vaultID)
        }
        func name() async throws -> String? { try await repo.allVaults().first?.attributes.name }
        func row() async throws -> VaultRecord { try #require(try await repo.vaultRecord(id: vaultID)) }
        func outgoing() async throws -> CKRecord { try #require(await engine.buildRecord(recordName: recordName)) }
        /// CloudKit accepted `record`.
        func acknowledge(_ record: CKRecord) async { await engine.markSynced(record) }
    }

    /// A device whose vault "Old" is already in iCloud.
    private func syncedDevice() async throws -> Device {
        let env = try await TestEnvironment.make()
        let device = Device(
            repo: env.vaults,
            engine: SyncEngine(database: env.database, containerIdentifier: "iCloud.test"),
            vaultID: env.vault.id)
        try await device.rename("Old")
        await device.acknowledge(try await device.outgoing())
        return device
    }

    /// Another device's version of the vault, last renamed at `updatedAt`
    /// (nil = written by an app version without that field).
    private func remote(_ device: Device, name: String, updatedAt: Date?) async throws -> CKRecord {
        var row = try await device.row()
        let key = try await device.repo.keyStore.vaultKey(vaultID: row.id, encVaultKey: row.encVaultKey)
        row.encAttributes = try EncryptedBlob.seal(VaultAttributes(name: name), key: key, aad: "vaultAttrs:\(row.id)")
        row.updatedAt = updatedAt
        row.ckSystemFields = nil
        return RecordCoder.record(
            for: row, recordID: CKRecord.ID(recordName: device.recordName, zoneID: .init(zoneName: SyncEngine.zoneName)))
    }

    @Test("A rename survives a conflict with the server's older copy", arguments: [nil, Date.distantPast])
    func renameSurvivesConflict(serverDate: Date?) async throws {
        let device = try await syncedDevice()
        let server = try await remote(device, name: "Old", updatedAt: serverDate)
        try await device.rename("New")

        await device.engine.applyRemoteRecord(server)

        #expect(try await device.name() == "New")
        #expect(try await device.row().syncState == "pending")
        // The retry updates the server's record instead of conflicting again.
        #expect(try await device.row().ckSystemFields == RecordCoder.archiveSystemFields(server))
    }

    @Test("A newer rename from another device is adopted")
    func newerRemoteRenameWins() async throws {
        let device = try await syncedDevice()
        try await device.rename("Mine")
        await device.engine.applyRemoteRecord(
            try await remote(device, name: "Theirs", updatedAt: Date().addingTimeInterval(60)))
        #expect(try await device.name() == "Theirs")
        #expect(try await device.row().syncState == "synced")
    }

    @Test("With no local rename waiting, the server's copy is adopted")
    func syncedVaultAdoptsServer() async throws {
        let device = try await syncedDevice()
        await device.engine.applyRemoteRecord(try await remote(device, name: "Theirs", updatedAt: nil))
        #expect(try await device.name() == "Theirs")
    }

    @Test("A rename made while an earlier one is uploading stays pending")
    func renameDuringUpload() async throws {
        let device = try await syncedDevice()
        try await device.rename("First")
        let inFlight = try await device.outgoing()
        try await device.rename("Second")

        await device.acknowledge(inFlight)
        #expect(try await device.row().syncState == "pending")
        await device.engine.applyRemoteRecord(inFlight)
        #expect(try await device.name() == "Second")

        await device.acknowledge(try await device.outgoing())
        #expect(try await device.row().syncState == "synced")
    }

    @Test("A rename still wins when this device's clock runs behind")
    func renameWithSlowClock() async throws {
        let device = try await syncedDevice()
        let server = try await remote(device, name: "Theirs", updatedAt: Date().addingTimeInterval(3600))
        await device.engine.applyRemoteRecord(server)
        try await device.rename("Mine")
        await device.engine.applyRemoteRecord(server)
        #expect(try await device.name() == "Mine")
    }

    @Test("Adopting a remote rename keeps the vault's items")
    func adoptingKeepsItems() async throws {
        let device = try await syncedDevice()
        let items = ItemRepository(database: device.repo.database, keyStore: device.repo.keyStore)
        try await items.create(VaultItem(vaultID: device.vaultID))
        await device.engine.applyRemoteRecord(
            try await remote(device, name: "Theirs", updatedAt: Date().addingTimeInterval(60)))
        #expect(try await items.allSummaries().count == 1)
    }

    @Test("Vaults in backups made before the sync fields existed still decode")
    func oldBackupDecodes() throws {
        let json = #"{"id":"v","encVaultKey":"AQ==","encAttributes":"AQ==","createdAt":0,"syncState":"synced"}"#
        let row = try JSONDecoder().decode(VaultRecord.self, from: Data(json.utf8))
        #expect(row.updatedAt == nil && row.ckSystemFields == nil)
    }
}
