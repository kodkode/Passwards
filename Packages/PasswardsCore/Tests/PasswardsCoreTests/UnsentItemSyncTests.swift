import CloudKit
import Foundation
import GRDB
import Testing
@testable import PasswardsCore

/// A vault is deleted on another device while this one has items in it that iCloud
/// hasn't seen. They stay, and so does the vault, with nothing else in it. The other
/// device deletes without fetching first, see `push(unchecked:)`; for one that does, see
/// `StaleDeletionTests`.
@Suite("Unsent items and deleted vaults")
struct UnsentItemSyncTests {
    private struct Setup {
        let zone: SyncTestZone, deleter: SyncTestDevice, here: SyncTestDevice
        let travel: Vault, item: VaultItem, file: String
        /// In the same vault, and unchanged.
        let other: VaultItem, otherFile: String
        var home: Vault { deleter.env.vault }
    }

    /// Two devices with the same vault and two items in it.
    private func setup() async throws -> Setup {
        let zone = SyncTestZone(), deleter = try await SyncTestDevice.make(zone)
        let travel = try await deleter.env.vaults.createVault(attributes: VaultAttributes(name: "Travel"))
        let (item, file) = try await deleter.env.itemWithFile(vaultID: travel.id)
        let (other, otherFile) = try await deleter.env.itemWithFile(vaultID: travel.id)
        try await deleter.push()
        return Setup(zone: zone, deleter: deleter, here: try await deleter.another(), travel: travel,
                     item: item, file: file, other: other, otherFile: otherFile)
    }

    private func deleteTravel(_ s: Setup) async throws {
        try await s.deleter.env.vaults.deleteVault(id: s.travel.id)
        try await s.deleter.push(unchecked: true)
    }

    /// All devices and iCloud end up with the same, and nothing goes on being sent.
    private func expectSettled(_ s: Setup, items: Set<String>, vaults: Set<String>, _ location: SourceLocation = #_sourceLocation) async throws {
        for device in [s.here, s.deleter, s.here] {
            try await device.push()
            try await device.pull()
            // As after an unlock; true if a file has to be uploaded again.
            if try await device.env.attachments.removeDropped() { try await device.push() }
        }
        let uploads = s.zone.uploads.count
        for device in [s.deleter, s.here, s.deleter, s.here] { try await device.push(); try await device.pull() }
        #expect(s.zone.uploads.count == uploads, "still sending", sourceLocation: location)
        #expect(s.zone.itemNames == Set(items.map { "item-\($0)" }), sourceLocation: location)
        #expect(s.zone.vaultNames == Set(vaults.map { "vault-\($0)" }), sourceLocation: location)
        for device in [s.here, s.deleter] {
            let all = try await device.env.items.allItems()
            #expect(all.count == items.count && Set(all.map(\.id)) == items, sourceLocation: location)
            #expect(try await device.env.vaults.allVaults().count == vaults.count, sourceLocation: location)
            #expect(try await device.vaultIDs() == vaults, sourceLocation: location)
            #expect(try await device.env.tombstones().isEmpty, sourceLocation: location)
            #expect(try await device.env.database.writer.read(SyncEngine.waitingRecords).isEmpty, sourceLocation: location)
            #expect(try await device.unconfirmed().isEmpty, sourceLocation: location)
        }
    }

    @Test("A changed item stays with its history and file, the unchanged one goes", arguments: [1, .max], [false, true])
    func editedItem(batch: Int, reversed: Bool) async throws {
        let s = try await setup()
        try await s.here.edit(s.item.id, notes: "written offline")
        try await deleteTravel(s)
        try await s.here.pull(batch: batch, reversed: reversed)

        #expect(try await s.here.env.items.item(id: s.item.id)?.details.notes == "written offline")
        #expect(try await s.here.versions(s.item.id) == 1)
        #expect(s.here.env.hasFile(s.file))
        #expect(try await s.here.env.row(s.other.id) == nil)
        #expect(!s.here.env.hasFile(s.otherFile))
        #expect(try await s.here.env.tombstones().isDisjoint(with: ["vault-\(s.travel.id)", "item-\(s.item.id)", "attach-\(s.file)"]))

        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.here.versions(s.item.id) == 1)
        #expect(try await s.deleter.env.items.item(id: s.item.id)?.details.notes == "written offline")
        #expect(try await s.deleter.env.attachments.decrypt(attachmentID: s.file) == Data("scan".utf8))
    }

    @Test("A new item stays, also when the deletion arrives while locked and the app is relaunched")
    func newItem() async throws {
        let s = try await setup()
        let (new, newFile) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        let masterKey = try #require(await s.here.env.keyStore.masterKey)
        await s.here.env.keyStore.lock()
        try await deleteTravel(s)
        try await s.here.pull()
        try await s.here.relaunch()
        try await s.here.push()
        await s.here.env.keyStore.setMasterKey(masterKey)
        try await expectSettled(s, items: [new.id], vaults: [s.home.id, s.travel.id])
        for device in [s.here, s.deleter] {
            #expect(try await device.env.attachments.decrypt(attachmentID: newFile) == Data("ticket".utf8))
        }
    }

    @Test("An item whose file iCloud doesn't have yet counts as unsent")
    func unsentFile() async throws {
        let s = try await setup()
        let (new, newFile) = try await s.here.env.itemWithFile("large file", vaultID: s.travel.id)
        try await s.here.push(except: ["attach-\(newFile)"])
        try await s.deleter.pull()
        try await deleteTravel(s)
        try await s.here.pull()
        #expect(s.here.env.hasFile(newFile))
        try await expectSettled(s, items: [new.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.attachments.decrypt(attachmentID: newFile) == Data("large file".utf8))
    }

    @Test("Sent before the deletion was fetched, as manual sync does", arguments: ["new", "edited", "moved in"])
    func sentBeforeFetch(what: String) async throws {
        let s = try await setup()
        var kept = s.item.id
        switch what {
        case "new": kept = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id).item.id
        case "edited": try await s.here.edit(s.item.id, notes: "written offline")
        default:
            kept = try await s.here.env.itemWithFile("ticket").item.id
            try await s.here.push()
            try await s.deleter.pull()
            try await s.here.pull()
            try await s.here.env.items.move(itemID: kept, toVault: s.travel.id)
        }
        try await deleteTravel(s)
        try await s.here.push()
        try await s.here.pull()
        try await expectSettled(s, items: [kept], vaults: [s.home.id, s.travel.id])
    }

    @Test("The same, while the deletion waits for another item's move", arguments: [false, true])
    func sentBeforeWaiting(relaunch: Bool) async throws {
        let s = try await setup()
        let (added, file) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        let new = try await moveAndDelete(s)
        try await s.here.push()
        try await s.here.pull()
        if relaunch { try await s.here.relaunch() }
        try await s.here.push()
        try await s.deleter.push(unchecked: true)
        try await expectSettled(s, items: [s.item.id, added.id], vaults: [s.home.id, s.travel.id, new.id])
        #expect(try await s.deleter.env.attachments.decrypt(attachmentID: file) == Data("ticket".utf8))
    }

    @Test("An item that was uploaded and then deleted with its vault isn't brought back")
    func uploadedThenDeleted() async throws {
        let s = try await setup()
        try await s.here.edit(s.item.id, notes: "seen by everyone")
        _ = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await s.here.push()
        try await s.deleter.pull()
        try await deleteTravel(s)
        try await s.here.pull(batch: 1)
        try await expectSettled(s, items: [], vaults: [s.home.id])
    }

    @Test("With nothing unsent, or only trash or a new vault name, the vault goes", arguments: ["nothing", "trash", "rename"])
    func nothingWorthKeeping(what: String) async throws {
        let s = try await setup()
        switch what {
        case "trash": try await s.here.env.items.moveToTrash(itemID: s.item.id)
        case "rename": try await s.here.env.vaults.updateVaultAttributes(VaultAttributes(name: "Trips"), vaultID: s.travel.id)
        default: break
        }
        try await deleteTravel(s)
        try await s.here.pull()
        #expect(try await s.here.env.items.allSummaries().isEmpty)
        #expect(!s.here.env.hasFile(s.file) && !s.here.env.hasFile(s.otherFile))
        try await expectSettled(s, items: [], vaults: [s.home.id])
    }

    @Test("Trash in a vault that stays for another item still goes")
    func trashBesideUnsent() async throws {
        let s = try await setup()
        try await s.here.edit(s.item.id, notes: "written offline")
        try await s.here.env.items.moveToTrash(itemID: s.other.id)
        try await deleteTravel(s)
        try await s.here.pull()
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
    }

    @Test("A deletion that can't be stored at first keeps the unsent item too")
    func databaseFailure() async throws {
        let s = try await setup()
        try await s.here.edit(s.item.id, notes: "written offline")
        try await deleteTravel(s)
        try await s.here.env.database.writer.write {
            try $0.execute(sql: "CREATE TRIGGER broken BEFORE UPDATE ON vault BEGIN SELECT RAISE(ABORT, 'no'); END")
            try $0.execute(sql: "CREATE TRIGGER brokenDelete BEFORE DELETE ON vault BEGIN SELECT RAISE(ABORT, 'no'); END")
        }
        try await s.here.pull()
        #expect(try await s.here.storedToken() < s.zone.number)
        #expect(try await s.here.env.items.item(id: s.item.id)?.details.notes == "written offline")
        try await s.here.env.database.writer.write { try $0.execute(sql: "DROP TRIGGER broken; DROP TRIGGER brokenDelete") }
        try await s.here.relaunch()
        try await s.here.pull()
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
    }

    @Test("A damaged row doesn't stop the deletion or cost the unsent item")
    func damagedRow() async throws {
        let s = try await setup()
        try await s.here.edit(s.item.id, notes: "written offline")
        let damaged = s.other.id
        try await s.here.env.database.writer.write {
            try $0.execute(sql: "UPDATE item SET updatedAt = 'not a date' WHERE id = ?", arguments: [damaged])
        }
        try await deleteTravel(s)
        try await s.here.pull()
        #expect(try await s.here.storedToken() == s.zone.number)
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
    }

    @Test("Two devices each keep something: one vault with both")
    func bothUnsent() async throws {
        let s = try await setup()
        let third = try await s.deleter.another()
        try await s.here.edit(s.item.id, notes: "written here")
        try await third.edit(s.other.id, notes: "written there")
        try await deleteTravel(s)
        for device in [s.here, third] { try await device.pull() }
        for device in [s.here, third, s.here] { try await device.push(); try await device.pull() }
        try await expectSettled(s, items: [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.items.item(id: s.item.id)?.details.notes == "written here")
        #expect(try await s.deleter.env.items.item(id: s.other.id)?.details.notes == "written there")
    }

    @Test("Deleting the vault again, once everything is sent, deletes it for good")
    func deletedAgain() async throws {
        let s = try await setup()
        try await s.here.edit(s.item.id, notes: "written offline")
        try await deleteTravel(s)
        try await s.here.pull()
        try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, s.travel.id])
        try await deleteTravel(s)
        try await s.here.pull()
        try await expectSettled(s, items: [], vaults: [s.home.id])
    }

    // MARK: Together with a move that hasn't arrived (see `MovedItemSyncTests`)

    /// The deleter moves `item` to a new vault and deletes the old one; the new vault
    /// isn't uploaded yet.
    private func moveAndDelete(_ s: Setup) async throws -> Vault {
        let new = try await s.deleter.env.vaults.createVault(attributes: VaultAttributes(name: "New"))
        try await s.deleter.env.items.move(itemID: s.item.id, toVault: new.id)
        try await s.deleter.push(except: ["vault-\(new.id)"], unchecked: true)
        try await s.deleter.env.vaults.deleteVault(id: s.travel.id)
        try await s.deleter.push(except: ["vault-\(new.id)"], unchecked: true)
        return new
    }

    @Test("One item is unsent, another is moving: both stay, each where it belongs", arguments: [1, .max], [false, true])
    func unsentBesideMove(batch: Int, reversed: Bool) async throws {
        let s = try await setup()
        try await s.here.edit(s.other.id, notes: "written offline")
        let new = try await moveAndDelete(s)
        try await s.here.pull(batch: batch, reversed: reversed)
        try await s.here.push()
        #expect(try await s.here.env.items.allItems().count == 2)
        #expect(s.here.env.hasFile(s.file) && s.here.env.hasFile(s.otherFile))
        #expect(try await s.here.env.tombstones().isEmpty)
        try await s.deleter.push(unchecked: true)
        try await expectSettled(s, items: [s.item.id, s.other.id], vaults: [s.home.id, s.travel.id, new.id])
        for device in [s.here, s.deleter] {
            #expect(try await device.env.row(s.item.id)?.vaultId == new.id)
            #expect(try await device.env.row(s.other.id)?.vaultId == s.travel.id)
            #expect(try await device.env.items.item(id: s.other.id)?.details.notes == "written offline")
        }
    }

    @Test("Changes made while the deletion waits are kept", arguments: ["edit the moving item", "add an item"], [false, true])
    func changeWhileWaiting(change: String, relaunch: Bool) async throws {
        let s = try await setup()
        let new = try await moveAndDelete(s)
        try await s.here.pull()
        var expected: Set<String> = [s.item.id]
        if change == "add an item" {
            expected.insert(try await s.here.env.itemWithFile("added", vaultID: s.travel.id).item.id)
        } else {
            try await s.here.edit(s.item.id, notes: "written here")
        }
        if relaunch { try await s.here.relaunch() }
        try await s.here.push()
        try await s.deleter.push(unchecked: true)
        try await expectSettled(s, items: expected, vaults: [s.home.id, s.travel.id, new.id])
        if change == "edit the moving item" {
            // The newest change wins, with the place it was made in.
            for device in [s.here, s.deleter] {
                let item = try #require(try await device.env.items.item(id: s.item.id))
                #expect(item.details.notes == "written here" && item.vaultID == s.travel.id)
            }
        } else {
            #expect(try await s.here.env.row(s.item.id)?.vaultId == new.id)
        }
    }

    @Test("The same item was changed here and moved there: the newest wins, the other is in the history", arguments: [false, true])
    func sameItem(hereIsNewer: Bool) async throws {
        let s = try await setup()
        if !hereIsNewer { try await s.here.edit(s.item.id, notes: "written here") }
        let new = try await moveAndDelete(s)
        if hereIsNewer { try await s.here.edit(s.item.id, notes: "written here") }
        try await s.here.pull()
        try await s.here.push()
        #expect(try await s.here.env.items.item(id: s.item.id)?.details.notes == "written here")
        try await s.deleter.push(unchecked: true)
        // If the move won, nothing unsent is left in the old vault, so it goes.
        try await expectSettled(s, items: [s.item.id], vaults: hereIsNewer ? [s.home.id, s.travel.id, new.id] : [s.home.id, new.id])
        let item = try #require(try await s.here.env.items.item(id: s.item.id))
        #expect(item.vaultID == (hereIsNewer ? s.travel.id : new.id))
        #expect((item.details.notes == "written here") == hereIsNewer)
        let versions = try await s.here.env.items.versions(itemID: s.item.id).map(\.details.notes)
        #expect(hereIsNewer || versions.contains("written here"))
        #expect(try await s.here.env.attachments.decrypt(attachmentID: s.file) == Data("scan".utf8))
    }

    // MARK: Uploaded, but not yet confirmed by a fetch

    @Test("Uploaded into a vault that was already deleted: stays, also after a restart", arguments: [false, true], [1, .max])
    func restartBeforeFetch(restart: Bool, batch: Int) async throws {
        let s = try await setup()
        let (new, file) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await deleteTravel(s)
        try await s.here.push()
        #expect(s.zone.itemNames.contains("item-\(new.id)"))
        if restart { try await s.here.relaunch() }
        try await s.here.pull(batch: batch)
        #expect(try await s.here.env.row(new.id) != nil)
        #expect(s.here.env.hasFile(file))
        #expect(try await s.here.env.tombstones().isDisjoint(with: ["item-\(new.id)", "attach-\(file)"]))
        try await s.here.push()
        #expect(s.zone.itemNames.contains("item-\(new.id)"))
        #expect(s.zone.records["attach-\(file)"] != nil)
        try await expectSettled(s, items: [new.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.attachments.decrypt(attachmentID: file) == Data("ticket".utf8))
    }

    @Test("The same, if the app quit before it heard that iCloud has the item", arguments: [false, true])
    func lostAnswer(restartAgain: Bool) async throws {
        let s = try await setup()
        let (new, file) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await deleteTravel(s)
        s.here.losesAnswers = true
        try await s.here.push()
        s.here.losesAnswers = false
        try await s.here.relaunch()
        try await s.here.push() // iCloud answers that it has them
        if restartAgain { try await s.here.relaunch() }
        try await s.here.pull()
        #expect(try await s.here.env.row(new.id) != nil)
        try await expectSettled(s, items: [new.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.attachments.decrypt(attachmentID: file) == Data("ticket".utf8))
    }

    @Test("A fetch confirms only what was uploaded before it began", arguments: [false, true])
    func uploadedDuringFetch(restart: Bool) async throws {
        let s = try await setup()
        _ = try await s.deleter.env.itemWithFile() // something to fetch
        try await s.deleter.push(unchecked: true)
        let (new, _) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await s.here.pull(during: {
            try await deleteTravel(s)
            try await s.here.push()
        })
        if restart { try await s.here.relaunch() }
        try await s.here.pull()
        #expect(try await s.here.env.row(new.id) != nil)
        try await s.here.push()
        #expect(s.zone.itemNames.contains("item-\(new.id)"))
        #expect(s.zone.vaultNames.contains("vault-\(s.travel.id)"))
    }

    @Test("It stays protected until its vault is in iCloud again")
    func deletionFetchedTwice() async throws {
        let s = try await setup()
        let (new, _) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await deleteTravel(s)
        try await s.here.push()
        // The token isn't stored, so after a relaunch the same deletion is fetched again.
        let token = try await s.here.env.database.syncMetaValue(key: SyncEngine.stateKey)
        for _ in 0..<2 {
            try await s.here.pull()
            #expect(try await s.here.env.row(new.id) != nil)
            try await s.here.env.database.setSyncMetaValue(try #require(token), key: SyncEngine.stateKey)
            try await s.here.relaunch()
        }
        try await expectSettled(s, items: [new.id], vaults: [s.home.id, s.travel.id])
    }

    @Test("Once confirmed, a deletion of its vault takes it again, also after a restart", arguments: [false, true])
    func confirmed(restart: Bool) async throws {
        let s = try await setup()
        _ = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await s.here.push()
        #expect(try await !s.here.unconfirmed().isEmpty)
        try await s.here.pull()
        #expect(try await s.here.unconfirmed().isEmpty)
        if restart { try await s.here.relaunch() }
        try await deleteTravel(s) // without having seen the new item
        try await s.here.pull()
        try await expectSettled(s, items: [], vaults: [s.home.id])
    }

    @Test("Uploaded, seen and deleted elsewhere: gone, whatever is confirmed here", arguments: ["item", "vault"], [false, true])
    func seenAndDeleted(what: String, restart: Bool) async throws {
        let s = try await setup()
        let (new, _) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await s.here.push()
        try await s.deleter.pull()
        if what == "item" {
            try await s.deleter.env.items.deletePermanently(itemID: new.id)
            try await s.deleter.push(unchecked: true)
        } else {
            try await deleteTravel(s)
        }
        if restart { try await s.here.relaunch() }
        try await s.here.pull(batch: 1)
        #expect(try await s.here.env.row(new.id) == nil)
        try await expectSettled(s, items: what == "item" ? [s.item.id, s.other.id] : [],
                                vaults: what == "item" ? [s.home.id, s.travel.id] : [s.home.id])
    }

    // MARK: Files

    @Test("Nothing goes into a vault whose deletion waits, files included")
    func fileOfWaitingVault() async throws {
        let s = try await setup()
        let new = try await moveAndDelete(s)
        try await s.here.pull()
        let (added, file) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        #expect(await s.here.engine.buildRecord(recordName: "item-\(added.id)") == nil)
        #expect(await s.here.engine.buildRecord(recordName: "attach-\(file)") == nil)
        let uploads = s.zone.uploads.count
        for _ in 0..<3 { try await s.here.push() }
        #expect(s.zone.uploads.count == uploads)
        try await s.deleter.push(unchecked: true)
        try await expectSettled(s, items: [s.item.id, added.id], vaults: [s.home.id, s.travel.id, new.id])
        #expect(s.zone.records["attach-\(file)"] != nil)
    }

    @Test("An item stays for a file iCloud didn't have when the deletion began to wait", arguments: [false, true], [false, true])
    func onlyFileUnsent(pushWhileWaiting: Bool, restart: Bool) async throws {
        let s = try await setup()
        let (added, file) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await s.here.push(except: ["attach-\(file)"])
        try await s.here.pull()
        let new = try await moveAndDelete(s)
        try await s.here.pull()
        #expect(try await s.here.env.row(added.id) != nil)
        if pushWhileWaiting { try await s.here.push() }
        if restart { try await s.here.relaunch() }
        try await s.deleter.push(unchecked: true)
        try await s.here.pull()
        #expect(try await s.here.env.row(added.id) != nil)
        #expect(s.here.env.hasFile(file))
        try await s.here.push()
        #expect(s.zone.itemNames.contains("item-\(added.id)"))
        #expect(s.zone.records["attach-\(file)"] != nil)
        try await expectSettled(s, items: [s.item.id, added.id], vaults: [s.home.id, s.travel.id, new.id])
    }

    @Test("A file sent before the deletion was fetched keeps its item", arguments: [false, true], [false, true])
    func fileSentBeforeFetch(deleterKnowsItem: Bool, answerLost: Bool) async throws {
        let s = try await setup()
        let (added, file) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await s.here.push(except: ["attach-\(file)"])
        try await s.here.pull()
        if deleterKnowsItem { try await s.deleter.pull() }
        try await deleteTravel(s)
        s.here.losesAnswers = answerLost
        try await s.here.push()
        s.here.losesAnswers = false
        try await s.here.relaunch()
        try await s.here.push()
        try await s.here.pull(batch: 1)
        #expect(try await s.here.env.row(added.id) != nil)
        try await expectSettled(s, items: [added.id], vaults: [s.home.id, s.travel.id])
        #expect(try await s.deleter.env.attachments.decrypt(attachmentID: file) == Data("ticket".utf8))
    }

    /// What was sent before the vault's deletion was fetched, while the vault is locked.
    enum Sent: CaseIterable { case nothing, itemOnly, fileOnly, both }

    @Test("Interrupted upload, restarts and a late new vault, while locked", arguments: Sent.allCases, [false, true])
    func combined(sent: Sent, answerLost: Bool) async throws {
        for restarts in [Set<Int>(), [1], [2], [1, 2, 3]] {
            let s = try await setup()
            let (added, file) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
            let itemName = "item-\(added.id)", fileName = "attach-\(file)"
            let new = try await moveAndDelete(s)
            let masterKey = try #require(await s.here.env.keyStore.masterKey)
            await s.here.env.keyStore.lock()

            s.here.losesAnswers = answerLost
            switch sent {
            case .nothing: break
            case .itemOnly: try await s.here.push(except: [fileName])
            case .fileOnly: try await s.here.push(except: [itemName])
            case .both: try await s.here.push()
            }
            s.here.losesAnswers = false
            if answerLost || restarts.contains(1) { try await s.here.relaunch() }
            try await s.here.pull(batch: 1)
            if restarts.contains(2) { try await s.here.relaunch() }
            for _ in 0..<2 { try await s.here.push() } // while the deletion waits
            #expect(try await s.here.env.row(added.id) != nil)
            try await s.deleter.push(unchecked: true)
            try await s.here.pull()
            if restarts.contains(3) { try await s.here.relaunch() }
            try await s.here.push()

            await s.here.env.keyStore.setMasterKey(masterKey)
            try await expectSettled(s, items: [s.item.id, added.id], vaults: [s.home.id, s.travel.id, new.id])
            #expect(try await s.deleter.env.attachments.decrypt(attachmentID: file) == Data("ticket".utf8))
            for name in [itemName, fileName] { #expect(s.zone.uploads.filter { $0 == name }.count == 1, "\(name) sent again") }

            // Deleted again, now that everyone has seen everything: that is meant.
            try await deleteTravel(s)
            try await s.here.pull(batch: 1)
            try await expectSettled(s, items: [s.item.id], vaults: [s.home.id, new.id])
            #expect(!s.here.env.hasFile(file))
        }
    }

    @Test("A third device brings the vault back while its deletion waits here")
    func backAgain() async throws {
        let s = try await setup()
        let third = try await s.deleter.another()
        try await third.edit(s.other.id, notes: "written there")
        let new = try await moveAndDelete(s)
        try await s.here.pull()
        let (added, file) = try await s.here.env.itemWithFile("ticket", vaultID: s.travel.id)
        try await s.here.push()
        #expect(s.zone.records["attach-\(file)"] == nil)
        try await s.deleter.push(unchecked: true)
        try await third.pull()
        try await third.push()
        try await s.here.pull()
        try await expectSettled(s, items: [s.item.id, s.other.id, added.id], vaults: [s.home.id, s.travel.id, new.id])
        #expect(s.zone.records["attach-\(file)"] != nil)
    }
}
