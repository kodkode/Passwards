import CloudKit
import Foundation
import GRDB
import Testing
@testable import PasswardsCore

/// Another device moves an item to a new vault and deletes the old one, but the new vault
/// isn't here yet. The item must survive that, here and in iCloud. The other device sends
/// its deletions without fetching first, see `push(unchecked:)`.
@Suite("Moved items and deleted vaults")
struct MovedItemSyncTests {
    private struct Setup {
        let zone: SyncTestZone, mover: SyncTestDevice, here: SyncTestDevice
        let old: Vault, new: Vault, item: VaultItem, file: String
        var newVault: String { "vault-\(new.id)" }
    }

    /// Both devices have the item in `old`. The mover then moves it to `new` and deletes
    /// `old`, and uploads that without `new`.
    private func setup(uploaded: Bool = true) async throws -> Setup {
        let zone = SyncTestZone(), mover = try await SyncTestDevice.make(zone)
        let old = try await mover.env.vaults.createVault(attributes: VaultAttributes(name: "Old"))
        let (item, file) = try await mover.env.itemWithFile(vaultID: old.id)
        try await mover.edit(item.id, notes: "second version")
        try await mover.push()
        let here = try await mover.another()
        try await here.edit(item.id, notes: "third version") // so there is history here
        try await here.push()
        try await mover.pull()
        let new = try await mover.env.vaults.createVault(attributes: VaultAttributes(name: "New"))
        try await mover.env.items.move(itemID: item.id, toVault: new.id)
        let setup = Setup(zone: zone, mover: mover, here: here, old: old, new: new, item: item, file: file)
        if uploaded {
            try await mover.push(except: [setup.newVault])
            try await deleteOld(setup)
        }
        return setup
    }

    private func deleteOld(_ s: Setup) async throws {
        try await s.mover.env.vaults.deleteVault(id: s.old.id)
        try await s.mover.push(except: [s.newVault], unchecked: true)
    }

    /// Still there with everything, and nothing here tells iCloud to delete it.
    private func expectKept(_ s: Setup, _ location: SourceLocation = #_sourceLocation) async throws {
        let item = try await s.here.env.items.item(id: s.item.id)
        #expect(item?.details.notes == "third version", sourceLocation: location)
        #expect(try await s.here.versions(s.item.id) == 1, sourceLocation: location)
        #expect(s.here.env.hasFile(s.file), sourceLocation: location)
        #expect(try await s.here.env.tombstones().isEmpty, sourceLocation: location)
    }

    /// The new vault arrived: both devices and iCloud agree, and nothing goes on being sent.
    private func expectMoved(_ s: Setup, _ location: SourceLocation = #_sourceLocation) async throws {
        try await expectKept(s, location)
        #expect(try await s.here.env.row(s.item.id)?.vaultId == s.new.id, sourceLocation: location)
        #expect(try await s.here.vaultIDs() == [s.here.env.vault.id, s.new.id], sourceLocation: location)
        #expect(try await s.here.env.items.allSummaries().count == 1, sourceLocation: location)
        #expect(try await s.here.env.attachments.decrypt(attachmentID: s.file) == Data("scan".utf8), sourceLocation: location)
        #expect(try await s.here.env.database.writer.read(SyncEngine.waitingRecords).isEmpty, sourceLocation: location)
        let uploads = s.zone.uploads.count
        for device in [s.here, s.mover, s.here, s.mover] { try await device.push(); try await device.pull() }
        #expect(s.zone.uploads.count == uploads, sourceLocation: location)
        #expect(try await s.mover.env.items.item(id: s.item.id)?.vaultID == s.new.id, sourceLocation: location)
        #expect(s.zone.vaultNames == [s.newVault, "vault-\(s.here.env.vault.id)"], sourceLocation: location)
        #expect(s.zone.itemNames == ["item-\(s.item.id)"], sourceLocation: location)
    }

    @Test("Move and deletion in one fetch, the new vault later", arguments: [1, 2, .max], [false, true])
    func oneFetch(batch: Int, reversed: Bool) async throws {
        let s = try await setup()
        try await s.here.pull(batch: batch, reversed: reversed)
        try await expectKept(s)
        try await s.here.push()
        try await expectKept(s)
        try await s.mover.push(unchecked: true)
        try await s.here.pull(batch: batch, reversed: reversed)
        try await expectMoved(s)
    }

    @Test("Everything at once, in any order", arguments: [1, 2, .max], [false, true])
    func complete(batch: Int, reversed: Bool) async throws {
        let s = try await setup()
        try await s.mover.push(unchecked: true)
        try await s.here.pull(batch: batch, reversed: reversed)
        try await expectMoved(s)
    }

    @Test("The deletion comes in a later fetch than the move")
    func laterFetch() async throws {
        let s = try await setup(uploaded: false)
        try await s.mover.push(except: [s.newVault], unchecked: true)
        try await s.here.pull()
        try await deleteOld(s)
        try await s.here.pull()
        try await expectKept(s)
        try await s.mover.push(unchecked: true)
        try await s.here.pull()
        try await expectMoved(s)
    }

    @Test("Also after relaunches, while locked, and without fetching the same again")
    func relaunchAndLocked() async throws {
        let s = try await setup()
        let masterKey = try #require(await s.here.env.keyStore.masterKey)
        await s.here.env.keyStore.lock()
        try await s.here.pull()
        for _ in 0..<2 {
            try await s.here.relaunch()
            try await s.here.push()
            try await s.here.pull()
        }
        #expect(try await s.here.storedToken() == s.zone.number)
        #expect(try await s.here.env.row(s.item.id) != nil)
        try await s.mover.push(unchecked: true)
        try await s.here.relaunch()
        try await s.here.pull()
        #expect(try await s.here.env.row(s.item.id)?.vaultId == s.new.id)
        await s.here.env.keyStore.setMasterKey(masterKey)
        try await expectMoved(s)
    }

    @Test("The move can't be stored for a while, also across a relaunch", arguments: [false, true])
    func databaseFailure(relaunch: Bool) async throws {
        let s = try await setup()
        try await s.mover.push(unchecked: true)
        // Not a constraint: that would mean the vault is missing.
        try await s.here.env.database.writer.write {
            try $0.execute(sql: "CREATE TRIGGER broken BEFORE UPDATE OF vaultId ON item BEGIN SELECT no_such_function(); END")
        }
        try await s.here.pull()
        #expect(await s.here.engine.failedRecords.count == 1)
        try await expectKept(s)
        if relaunch { try await s.here.relaunch() }
        try await s.here.push()
        try await expectKept(s)
        try await s.here.env.database.writer.write { try $0.execute(sql: "DROP TRIGGER broken") }
        if relaunch { try await s.here.pull() } else { await s.here.engine.finishFetch() }
        try await expectMoved(s)
    }

    @Test("The deletion itself can't be stored at first")
    func failedDeletion() async throws {
        let s = try await setup()
        try await s.here.env.database.writer.write {
            try $0.execute(sql: "CREATE TRIGGER brokenMeta BEFORE INSERT ON syncMeta BEGIN SELECT RAISE(ABORT, 'no'); END")
            try $0.execute(sql: "CREATE TRIGGER brokenDelete BEFORE DELETE ON vault BEGIN SELECT RAISE(ABORT, 'no'); END")
        }
        try await s.here.pull()
        try await expectKept(s)
        try await s.here.env.database.writer.write { try $0.execute(sql: "DROP TRIGGER brokenMeta; DROP TRIGGER brokenDelete") }
        await s.here.engine.finishFetch()
        try await expectKept(s)
        try await s.mover.push(unchecked: true)
        try await s.here.pull()
        try await expectMoved(s)
    }

    @Test("Manual sync finishes it when the item couldn't be fetched as its vault arrived")
    func manualSync() async throws {
        let s = try await setup()
        try await s.here.pull()
        try await s.mover.push(unchecked: true)
        s.zone.isOffline = true
        try await s.here.pull()
        try await expectKept(s)
        await s.here.engine.settleFetched() // still offline
        try await expectKept(s)
        s.zone.isOffline = false
        await s.here.engine.settleFetched() // what `manualSync` does after a fetch without news
        try await expectMoved(s)
    }

    @Test("This device's only vault isn't brought back while the new one is on its way")
    func onlyVault() async throws {
        let zone = SyncTestZone(), mover = try await SyncTestDevice.make(zone)
        let (item, file) = try await mover.env.itemWithFile()
        try await mover.push()
        let here = try await mover.another()
        let new = try await mover.env.vaults.createVault(attributes: VaultAttributes(name: "New"))
        try await mover.env.items.move(itemID: item.id, toVault: new.id)
        try await mover.push(except: ["vault-\(new.id)"])
        try await mover.env.vaults.deleteVault(id: mover.env.vault.id)
        try await mover.push(except: ["vault-\(new.id)"])
        try await here.pull()
        try await here.push()
        #expect(zone.vaultNames.isEmpty)
        #expect(try await here.env.row(item.id) != nil)
        try await mover.push()
        try await here.pull()
        try await here.push()
        #expect(try await here.vaultIDs() == [new.id])
        #expect(try await here.env.row(item.id)?.vaultId == new.id)
        #expect(here.env.hasFile(file))
        #expect(zone.vaultNames == ["vault-\(new.id)"])
    }

    @Test("Renaming the old vault meanwhile doesn't bring it back")
    func renamedMeanwhile() async throws {
        let s = try await setup()
        try await s.here.pull()
        try await s.here.env.vaults.updateVaultAttributes(VaultAttributes(name: "Renamed"), vaultID: s.old.id)
        try await s.here.push()
        #expect(!s.zone.vaultNames.contains("vault-\(s.old.id)"))
        try await s.mover.push(unchecked: true)
        try await s.here.pull()
        try await expectMoved(s)
    }

    @Test("The item moved on to a vault that is here: nothing waits any more")
    func movedOn() async throws {
        let s = try await setup()
        try await s.here.pull()
        let home = s.here.env.vault.id
        try await s.mover.env.items.move(itemID: s.item.id, toVault: home)
        try await s.mover.push(except: [s.newVault], unchecked: true)
        try await s.here.pull()
        try await expectKept(s)
        #expect(try await s.here.env.row(s.item.id)?.vaultId == home)
        #expect(try await s.here.vaultIDs() == [home])
        #expect(try await s.here.env.database.writer.read(SyncEngine.waitingRecords).isEmpty)
    }

    @Test("What was really deleted goes: the moved item, its new vault, and the rest of the old one", arguments: ["item", "new vault"])
    func reallyDeleted(what: String) async throws {
        let s = try await setup(uploaded: false)
        // Uploaded here before the vault was deleted, and never seen by the other device.
        let (_, otherFile) = try await s.here.env.itemWithFile(vaultID: s.old.id)
        try await s.here.push()
        try await s.here.pull()
        try await s.mover.push(except: [s.newVault], unchecked: true)
        try await deleteOld(s)
        try await s.here.pull()
        try await expectKept(s)
        if what == "item" {
            try await s.mover.env.items.deletePermanently(itemID: s.item.id)
        } else {
            try await s.mover.env.vaults.deleteVault(id: s.new.id)
        }
        try await s.mover.push(except: [s.newVault], unchecked: true)
        try await s.here.pull()
        try await s.here.push()
        #expect(try await s.here.env.items.allSummaries().isEmpty)
        #expect(try await s.here.vaultIDs() == [s.here.env.vault.id])
        #expect(!s.here.env.hasFile(s.file) && !s.here.env.hasFile(otherFile))
        #expect(s.zone.itemNames.isEmpty)
        #expect(try await s.here.env.tombstones().isEmpty)
    }

    @Test("An older change made here doesn't overwrite a move that is still waiting", arguments: ["edit", "trash"])
    func olderChangeHere(change: String) async throws {
        let s = try await setup(uploaded: false)
        if change == "edit" { try await s.here.edit(s.item.id, notes: "older edit") } else { try await s.here.env.items.moveToTrash(itemID: s.item.id) }
        // The mover's change is the newer one.
        try await s.mover.edit(s.item.id, notes: "newest version")
        try await s.mover.push(except: [s.newVault], unchecked: true)
        try await s.here.push()
        try await s.here.pull()
        #expect(s.zone.records["item-\(s.item.id)"]?["vaultId"] as? String == s.new.id)
        try await s.here.push()
        #expect(s.zone.records["item-\(s.item.id)"]?["vaultId"] as? String == s.new.id)

        try await s.mover.push(unchecked: true)
        try await s.here.pull()
        try await s.here.push()
        let item = try #require(try await s.here.env.items.item(id: s.item.id))
        #expect(item.vaultID == s.new.id && item.trashedAt == nil)
        #expect(item.details.notes == "newest version")
        #expect(try await s.here.env.items.versions(itemID: s.item.id).contains { $0.details.notes == "older edit" } == (change == "edit"))
    }

    @Test("Another iCloud account starts without waiting deletions")
    func otherAccount() async throws {
        let s = try await setup()
        try await s.here.pull()
        try await s.here.engine.uploadEverythingAgain(newAccount: true)
        await s.here.engine.enqueuePendingChanges()
        #expect(try await s.here.vaultIDs().contains(s.old.id))
        #expect(await s.here.engine.buildRecord(recordName: "vault-\(s.old.id)") != nil)
        try await expectKept(s)
    }
}
