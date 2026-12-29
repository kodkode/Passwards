import CloudKit
import Foundation
import GRDB
import Testing
@testable import PasswardsCore

/// Something is deleted here while iCloud has a version of it that this device hasn't
/// seen. A deletion only covers what was seen: the newer version stays.
@Suite("Deletions that didn't know the newest version")
struct StaleDeletionTests {
    private struct Setup {
        let zone: SyncTestZone, deleter: SyncTestDevice, editor: SyncTestDevice
        let travel: Vault, item: VaultItem, file: String
        /// In the same vault, and unchanged.
        let other: VaultItem
        var home: Vault { deleter.env.vault }
    }

    enum Deleted: CaseIterable { case vault, item }

    /// Two devices with the same vault and two items in it.
    private func setup() async throws -> Setup {
        let zone = SyncTestZone(), deleter = try await SyncTestDevice.make(zone)
        let travel = try await deleter.env.vaults.createVault(attributes: VaultAttributes(name: "Travel"))
        let (item, file) = try await deleter.env.itemWithFile(vaultID: travel.id)
        let (other, _) = try await deleter.env.itemWithFile(vaultID: travel.id)
        try await deleter.push()
        return Setup(zone: zone, deleter: deleter, editor: try await deleter.another(), travel: travel, item: item, file: file, other: other)
    }

    private func delete(_ what: Deleted, _ s: Setup) async throws {
        switch what {
        case .vault: try await s.deleter.env.vaults.deleteVault(id: s.travel.id)
        case .item: try await s.deleter.env.items.deletePermanently(itemID: s.item.id)
        }
    }

    /// All devices and iCloud end up with the same, and nothing goes on being sent.
    private func expectSettled(_ s: Setup, _ more: [SyncTestDevice] = [], items: Set<String>, vaults: Set<String>, _ location: SourceLocation = #_sourceLocation) async throws {
        let devices = [s.deleter, s.editor] + more
        for device in devices + devices {
            try await device.push()
            try await device.pull()
            if try await device.env.attachments.removeDropped() { try await device.push() } // as after an unlock
        }
        let uploads = s.zone.uploads.count
        for device in devices + devices { try await device.push(); try await device.pull() }
        #expect(s.zone.uploads.count == uploads, "still sending", sourceLocation: location)
        #expect(s.zone.itemNames == Set(items.map { "item-\($0)" }), sourceLocation: location)
        #expect(s.zone.vaultNames == Set(vaults.map { "vault-\($0)" }), sourceLocation: location)
        for device in devices {
            #expect(try await Set(device.env.items.allItems().map(\.id)) == items, sourceLocation: location)
            #expect(try await device.vaultIDs() == vaults, sourceLocation: location)
            #expect(try await device.env.tombstones().isEmpty, sourceLocation: location)
            #expect(try await device.env.database.writer.read(SyncEngine.waitingRecords).isEmpty, sourceLocation: location)
            #expect(try await device.unconfirmed().isEmpty, sourceLocation: location)
        }
    }

    // MARK: What has to stay

    @Test("An edit uploaded before the deletion stays on every device, with its file", arguments: Deleted.allCases, [false, true])
    func editedElsewhere(what: Deleted, fetchesFirst: Bool) async throws {
        let s = try await setup()
        try await delete(what, s)
        try await s.editor.edit(s.item.id, notes: "new password")
        try await s.editor.push()
        if fetchesFirst { try await s.deleter.pull() }
        try await s.deleter.push()
        try await s.editor.pull()
        #expect(try await s.editor.env.items.item(id: s.item.id)?.details.notes == "new password")

        try await expectSettled(s, items: what == .vault ? [s.item.id] : [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id])
        for device in [s.deleter, s.editor] {
            #expect(try await device.env.items.item(id: s.item.id)?.details.notes == "new password")
            #expect(try await device.env.attachments.decrypt(attachmentID: s.file) == Data("scan".utf8))
        }
    }

    @Test("Also when changes arrive one by one, in any order, and both apps are reopened", arguments: Deleted.allCases, [false, true])
    func batchesAndRelaunch(what: Deleted, reversed: Bool) async throws {
        let s = try await setup()
        try await delete(what, s)
        try await s.editor.edit(s.item.id, notes: "new password")
        try await s.editor.push()
        for device in [s.deleter, s.editor] { try await device.relaunch() }
        try await s.deleter.pull(batch: 1, reversed: reversed)
        try await s.deleter.relaunch()
        try await expectSettled(s, items: what == .vault ? [s.item.id] : [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.items.item(id: s.item.id)?.details.notes == "new password")
        #expect(s.deleter.env.hasFile(s.file) && s.editor.env.hasFile(s.file))
    }

    @Test("A new item with a file brings its deleted vault back, with the vault's newest name", arguments: [1, .max], [false, true])
    func newItem(batch: Int, reversed: Bool) async throws {
        let s = try await setup()
        try await delete(.vault, s)
        let (ticket, file) = try await s.editor.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await s.editor.env.vaults.updateVaultAttributes(VaultAttributes(name: "Holidays"), vaultID: s.travel.id)
        try await s.editor.push()
        try await s.deleter.pull(batch: batch, reversed: reversed)
        try await expectSettled(s, items: [ticket.id], vaults: [s.home.id, s.travel.id])
        for device in [s.deleter, s.editor] {
            #expect(try await device.env.vaults.allVaults().first { $0.id == s.travel.id }?.attributes.name == "Holidays")
            #expect(try await device.env.attachments.decrypt(attachmentID: file) == Data("ticket".utf8))
        }
    }

    @Test("An edit the deleting device never saw stays, although it had a later one of its own", arguments: Deleted.allCases)
    func ownUnsentEdit(what: Deleted) async throws {
        let s = try await setup()
        try await s.editor.edit(s.item.id, notes: "written there")
        try await s.deleter.edit(s.item.id, notes: "written here later, then deleted")
        try await delete(what, s)
        try await s.editor.push()
        try await expectSettled(s, items: what == .vault ? [s.item.id] : [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.items.item(id: s.item.id)?.details.notes == "written there")
    }

    @Test("An item moved out elsewhere stays in its new vault, and the old one goes", arguments: [false, true])
    func movedOut(toNewVault: Bool) async throws {
        let s = try await setup()
        try await delete(.vault, s)
        let target = toNewVault ? try await s.editor.env.vaults.createVault(attributes: VaultAttributes(name: "New")).id : s.home.id
        try await s.editor.env.items.move(itemID: s.item.id, toVault: target)
        try await s.editor.push()
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, target])
        #expect(s.deleter.env.hasFile(s.file) && s.editor.env.hasFile(s.file))
    }

    @Test("An item restored from the trash elsewhere stays, although it was deleted for good here")
    func restoredElsewhere() async throws {
        let s = try await setup()
        try await s.deleter.env.items.moveToTrash(itemID: s.item.id)
        try await s.deleter.push()
        try await s.editor.pull()
        try await delete(.item, s)
        try await s.editor.env.items.restoreFromTrash(itemID: s.item.id)
        try await s.editor.push()
        try await expectSettled(s, items: [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id])
    }

    @Test("A third device's edit stays too", arguments: Deleted.allCases)
    func thirdDevice(what: Deleted) async throws {
        let s = try await setup(), third = try await s.deleter.another()
        try await delete(what, s)
        try await third.edit(s.item.id, notes: "third")
        try await third.push()
        try await s.deleter.push()
        try await s.editor.pull()
        try await expectSettled(s, [third], items: what == .vault ? [s.item.id] : [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.editor.env.items.item(id: s.item.id)?.details.notes == "third")
    }

    // MARK: What has to go

    @Test("A deletion that saw the newest version stands, also after a relaunch", arguments: Deleted.allCases, [false, true])
    func informed(what: Deleted, relaunches: Bool) async throws {
        let s = try await setup()
        try await s.editor.edit(s.item.id, notes: "seen")
        try await s.editor.push()
        try await s.deleter.pull()
        try await delete(what, s)
        if relaunches { try await s.deleter.relaunch(); try await s.editor.relaunch() }
        try await s.deleter.push()
        try await s.editor.pull()
        #expect(try await s.editor.env.row(s.item.id) == nil)
        try await expectSettled(s, items: what == .vault ? [] : [s.other.id], vaults: what == .vault ? [s.home.id] : [s.home.id, s.travel.id])
    }

    enum Harmless: CaseIterable { case nothing, trashing, renaming, sendingAgain }

    @Test("Nothing comes back for what isn't a newer version to keep", arguments: Deleted.allCases, Harmless.allCases)
    func staysDeleted(what: Deleted, change: Harmless) async throws {
        let s = try await setup()
        try await delete(what, s)
        switch change {
        case .nothing: break
        case .trashing: try await s.editor.env.items.moveToTrash(itemID: s.item.id)
        case .renaming: try await s.editor.env.vaults.updateVaultAttributes(VaultAttributes(name: "Holidays"), vaultID: s.travel.id)
        case .sendingAgain: // the same version, as a new record
            try await s.editor.env.database.writer.write { try $0.execute(sql: "UPDATE item SET syncState = 'pending'") }
        }
        try await s.editor.push()
        try await expectSettled(s, items: what == .vault ? [] : [s.other.id], vaults: what == .vault ? [s.home.id] : [s.home.id, s.travel.id])
    }

    @Test("What came back can be deleted again", arguments: Deleted.allCases)
    func deletedAgain(what: Deleted) async throws {
        let s = try await setup()
        try await delete(what, s)
        try await s.editor.edit(s.item.id, notes: "new password")
        try await s.editor.push()
        try await s.deleter.pull()
        try await #require(s.deleter.env.row(s.item.id) != nil)
        try await delete(what, s)
        try await expectSettled(s, items: what == .vault ? [] : [s.other.id], vaults: what == .vault ? [s.home.id] : [s.home.id, s.travel.id])
        #expect(!s.deleter.env.hasFile(s.file) && !s.editor.env.hasFile(s.file))
    }

    // MARK: Review of Phase 2.1 (PW-01C)

    @Test("Two devices, a vault deleted offline: the edit survives whether or not it was uploaded first", arguments: [false, true], [false, true])
    func offlineVaultDeletion(uploadFirst: Bool, restart: Bool) async throws {
        let s = try await setup()
        try await delete(.vault, s)
        try await s.editor.edit(s.item.id, notes: "new offline edit")
        if uploadFirst {
            try await s.editor.push()
            #expect(try await s.editor.unconfirmed().contains("item-\(s.item.id)"))
        }
        try await s.deleter.push()
        if restart { try await s.editor.relaunch() }
        try await s.editor.pull()
        #expect(try await s.editor.env.items.item(id: s.item.id)?.details.notes == "new offline edit")
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
    }

    // MARK: When something goes wrong in between

    @Test("Without its vault the item waits, no deletion is sent, and later all is well", arguments: [false, true])
    func vaultCannotBeFetched(relaunches: Bool) async throws {
        let s = try await setup()
        try await delete(.vault, s)
        try await s.editor.edit(s.item.id, notes: "new password")
        try await s.editor.push()
        s.zone.isOffline = true
        try await s.deleter.push()
        #expect(s.zone.itemNames.count == 2 && s.zone.vaultNames.count == 2)
        #expect(try await s.deleter.storedToken() < s.zone.number) // or a relaunch would forget it
        if relaunches { try await s.deleter.relaunch() }
        s.zone.isOffline = false
        if !relaunches { await s.deleter.engine.finishFetch() } // as at the next sync
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.items.item(id: s.item.id)?.details.notes == "new password")
    }

    @Test("The deletion crosses the edit on its way: this device keeps it and uploads it again", arguments: Deleted.allCases)
    func crossing(what: Deleted) async throws {
        let s = try await setup()
        try await delete(what, s)
        let sent = try await s.deleter.env.tombstones().sorted()
        try await s.editor.edit(s.item.id, notes: "new password")
        try await s.editor.push()
        try await s.deleter.pull() // the edit arrives while iCloud is deleting it
        for name in sent { s.zone.delete(name, from: s.deleter) }
        #expect(await s.deleter.engine.noteDeleted(sent.map { CKRecord.ID(recordName: $0, zoneID: CKRecordZone.ID(zoneName: SyncEngine.zoneName)) }))
        try await expectSettled(s, items: what == .vault ? [s.item.id] : [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id])
        for device in [s.deleter, s.editor] {
            #expect(try await device.env.items.item(id: s.item.id)?.details.notes == "new password")
            #expect(try await device.env.attachments.decrypt(attachmentID: s.file) == Data("scan".utf8))
        }
    }

    @Test("An edit that arrives while the deletion is compared isn't deleted by a check that began before it")
    func deletedWhileFetching() async throws {
        let s = try await setup()
        try await s.deleter.env.items.deletePermanently(itemID: s.other.id)
        try await s.deleter.checkDeletions {
            // iCloud has already answered this fetch.
            try await s.editor.edit(s.item.id, notes: "new password")
            try await s.editor.push()
            try await delete(.item, s)
        }
        #expect(try await s.deleter.engine.deletionsToSend().allSatisfy { !$0.contains(s.item.id) })
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
    }

    @Test("iCloud has the item in a vault that isn't here yet: deleting it here doesn't delete that version", arguments: Deleted.allCases)
    func waitingMove(what: Deleted) async throws {
        let s = try await setup()
        let new = try await s.editor.env.vaults.createVault(attributes: VaultAttributes(name: "New"))
        try await s.editor.env.items.move(itemID: s.item.id, toVault: new.id)
        try await s.editor.push(except: ["vault-\(new.id)"])
        try await s.deleter.pull()
        try await #require(s.deleter.env.row(s.item.id)?.vaultId == s.travel.id)
        try await delete(what, s)
        try await s.deleter.push()
        #expect(s.zone.itemNames.contains("item-\(s.item.id)"))
        try await expectSettled(s, items: what == .vault ? [s.item.id] : [s.item.id, s.other.id],
                                vaults: what == .vault ? [s.home.id, new.id] : [s.home.id, s.travel.id, new.id])
        #expect(s.deleter.env.hasFile(s.file))
    }

    @Test("Uploaded again before the deletion of its file was sent: the file stays, and that is no news")
    func fileDeletionLeftOver() async throws {
        let s = try await setup()
        try await s.editor.edit(s.item.id, notes: "unsent")
        try await delete(.item, s)
        try await s.deleter.push(except: ["attach-\(s.file)"])
        try await s.editor.pull()
        try await s.editor.push()
        try await s.deleter.pull()
        #expect(try await s.deleter.env.tombstones().isEmpty)
        #expect(try await s.deleter.env.attachments.decrypt(attachmentID: s.file) == Data("scan".utf8))
        try await expectSettled(s, items: [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.database.takeReturnedItems().isEmpty)
    }

    enum Trouble: CaseIterable { case notSent, failed, answerLost }

    @Test("A deletion that didn't get through is compared again before it is retried", arguments: Deleted.allCases, Trouble.allCases)
    func retried(what: Deleted, trouble: Trouble) async throws {
        for restarts in [false, true] {
            let s = try await setup()
            try await delete(what, s)
            let deletions = try await s.deleter.env.tombstones()
            s.deleter.failsDeletions = trouble == .failed
            s.deleter.losesAnswers = trouble == .answerLost
            try await s.deleter.push(except: trouble == .notSent ? Set(deletions) : [])
            (s.deleter.failsDeletions, s.deleter.losesAnswers) = (false, false)
            #expect(s.zone.itemNames.contains("item-\(s.item.id)") == (trouble != .answerLost))
            #expect(try await s.deleter.engine.deletionsToSend().isEmpty)
            #expect(try await s.deleter.engine.deletionsToCheck() == Set(deletions))

            try await s.editor.edit(s.item.id, notes: "change before the retry")
            try await s.editor.push()
            if restarts { try await s.deleter.relaunch() }
            try await s.deleter.push()
            try await s.editor.pull()
            #expect(try await s.editor.env.items.item(id: s.item.id)?.details.notes == "change before the retry")
            // With a lost answer, the other item is gone and only the vault comes back.
            try await expectSettled(s, items: what == .vault ? [s.item.id] : [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id])
        }
    }

    @Test("While the fetch works but the deletion fails, the retries become rare; one that gets through resets that")
    func retriesBecomeRare() async throws {
        let s = try await setup(), engine = s.deleter.engine
        try await delete(.item, s)
        s.deleter.failsDeletions = true
        var delays: [Duration] = []
        for _ in 1...12 {
            try await s.deleter.push()
            #expect(try await !engine.deletionsToCheck().isEmpty)
            delays.append(await engine.nextDeletionCheckDelay())
        }
        #expect(delays == [2, 4, 8, 16, 32, 64, 128, 256, 512, 900, 900, 900].map { .seconds($0) })

        s.deleter.failsDeletions = false
        try await s.deleter.push()
        #expect(try await engine.deletionsToCheck().isEmpty)
        #expect(await engine.nextDeletionCheckDelay() == SyncEngine.firstCheckDelay)
    }

    @Test("A check allows one request, and leaves the deletions that weren't in it")
    func oneRequest() async throws {
        let s = try await setup(), engine = s.deleter.engine
        try await delete(.vault, s)
        let all = try await engine.deletionsToCheck(), first = "item-\(s.item.id)"
        try await s.deleter.pull()
        await engine.noteChecked(all)
        await engine.useCheck(for: [first])
        #expect(try await Set(engine.deletionsToSend()) == all.subtracting([first])) // the next batch of the same send
        #expect(try await engine.deletionsToCheck().contains(first))
    }

    @Test("Without a newer version, a retried deletion still goes through", arguments: Deleted.allCases, Trouble.allCases)
    func retriedUnchanged(what: Deleted, trouble: Trouble) async throws {
        let s = try await setup()
        try await delete(what, s)
        let deletions = try await s.deleter.env.tombstones()
        s.deleter.failsDeletions = trouble == .failed
        s.deleter.losesAnswers = trouble == .answerLost
        try await s.deleter.push(except: trouble == .notSent ? Set(deletions) : [])
        (s.deleter.failsDeletions, s.deleter.losesAnswers) = (false, false)
        try await expectSettled(s, items: what == .vault ? [] : [s.other.id], vaults: what == .vault ? [s.home.id] : [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.database.takeReturnedItems().isEmpty)
    }

    @Test("Deleted by an earlier version of the app: only a later change comes back", arguments: [false, true])
    func earlierVersion(changesLater: Bool) async throws {
        let s = try await setup()
        if !changesLater { try await s.editor.edit(s.item.id, notes: "unseen, but from before") }
        try await Task.sleep(for: .milliseconds(5))
        try await delete(.vault, s)
        try await s.deleter.env.database.writer.write { db in
            try db.execute(sql: "UPDATE tombstone SET purgedItem = NULL")
            try db.execute(sql: "DELETE FROM syncMeta WHERE key GLOB 'deletedVersion:*'")
        }
        try await Task.sleep(for: .milliseconds(5))
        if changesLater { try await s.editor.edit(s.item.id, notes: "later") }
        try await s.editor.push()
        try await expectSettled(s, items: changesLater ? [s.item.id] : [], vaults: changesLater ? [s.home.id, s.travel.id] : [s.home.id])
    }

    @Test("A deletion of the version just uploaded stands, also if its answer came too late")
    func deletedWhileUploading() async throws {
        let s = try await setup()
        try await s.deleter.edit(s.item.id, notes: "first")
        let record = try #require(await s.deleter.engine.buildRecord(recordName: "item-\(s.item.id)"))
        try await s.deleter.edit(s.item.id, notes: "second")
        try await delete(.item, s)
        try s.zone.save(record, from: s.deleter)
        await s.deleter.engine.markSynced(record)
        await s.deleter.engine.applyRemoteRecord(record) // iCloud sends back what this device uploaded
        #expect(try await s.deleter.env.row(s.item.id) == nil)
        try await expectSettled(s, items: [s.other.id], vaults: [s.home.id, s.travel.id])
    }

    // MARK: Afterwards

    @Test("Nothing about a settled deletion is left in the database", arguments: [false, true])
    func leavesNothing(comesBack: Bool) async throws {
        let s = try await setup()
        try await delete(.vault, s)
        if comesBack { try await s.editor.edit(s.item.id, notes: "new password") }
        try await s.editor.push()
        try await expectSettled(s, items: comesBack ? [s.item.id] : [], vaults: comesBack ? [s.home.id, s.travel.id] : [s.home.id])
        for device in [s.deleter, s.editor] {
            #expect(try await device.env.database.writer.read { try String.fetchAll($0, sql: "SELECT key FROM syncMeta WHERE key GLOB 'deletedVersion:*'") }.isEmpty)
        }
    }

    @Test("The user hears once what came back, on the device that had deleted it, and not about a purge")
    func returnedItems() async throws {
        let s = try await setup()
        try await delete(.vault, s)
        try await s.editor.edit(s.item.id, notes: "new password")
        try await s.editor.push()
        try await s.deleter.push()
        try await s.deleter.relaunch()
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.editor.env.database.takeReturnedItems().isEmpty)
        #expect(try await s.deleter.env.database.takeReturnedItems() == [s.item.id])
        #expect(try await s.deleter.env.database.takeReturnedItems().isEmpty)

        let old = Date().addingTimeInterval(-35 * 86_400)
        try await s.deleter.env.database.writer.write { try $0.execute(sql: "UPDATE item SET trashedAt = ?, updatedAt = ?", arguments: [old, old]) }
        try await s.deleter.env.items.purgeTrash()
        try await s.editor.edit(s.item.id, notes: "kept")
        try await s.editor.push()
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.database.takeReturnedItems().isEmpty)
    }
}
