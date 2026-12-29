import CloudKit
import Foundation

/// iCloud, as far as replacing the account in it needs.
protocol ReplacementCloud: Sendable {
    /// nil if there is none.
    func accountRecord() async throws -> CKRecord?
    /// One request. Fails if the record changed since it was fetched. Returns what iCloud
    /// holds now.
    func save(_ record: CKRecord) async throws -> CKRecord
    /// Every record in the zone, with iCloud's own time of its last change.
    func allRecords() async throws -> [(id: CKRecord.ID, changed: Date?)]
    func delete(_ ids: [CKRecord.ID]) async throws
}

/// Another Passwards account in iCloud, as shown to the user before it's replaced.
public struct OtherCloudAccount: Equatable, Sendable {
    public let id, email: String
    public let items: Int
    public let lastChange: Date?

    public init(id: String, email: String, items: Int, lastChange: Date?) {
        self.id = id
        self.email = email
        self.items = items
        self.lastChange = lastChange
    }
}

public enum ReplacementOutcome: Equatable, Sendable {
    case replaced
    /// iCloud no longer holds the account the user was shown. Nothing was changed.
    case changedMeanwhile
    /// There's no conflict, or a replacement is already running.
    case notNeeded
}

/// Puts this device's account in the place of another Passwards account in iCloud, after
/// the user confirmed it: the way out of `accountConflict`.
///
/// The zone isn't deleted, because a device with the old account answers that by uploading
/// its whole vault again. Instead the account record is overwritten first, which makes such
/// a device halt with a conflict. Then the old account's records go, and only then does
/// sync start. Everything is read before anything is changed, and what has to go is stored
/// just before the overwrite, so a lost connection after it can't leave old records that
/// would be taken for this account's. A restore keeps that note for the same reason.
extension SyncEngine {
    struct Replacement: Codable, Equatable {
        /// This device's account, and the old one's records.
        let account: String
        let records: [String]
        /// iCloud's time of the overwrite, only from the answer to it: the record can
        /// change again later. Anything older isn't this account's either.
        var replacedAt: Date?
    }

    static let replacementKey = "accountReplacement"

    /// The account that isn't this device's; nil if there is none.
    public func otherCloudAccount() async throws -> OtherCloudAccount? {
        guard let record = try await cloud.accountRecord(), let account = RecordCoder.accountKeyRecord(from: record),
              account.accountID != (await localAccountID()) else { return nil }
        let all = try await cloud.allRecords()
        return OtherCloudAccount(
            id: account.accountID, email: account.email, items: all.count { $0.id.recordName.hasPrefix("item-") },
            lastChange: all.compactMap(\.changed).max())
    }

    /// `old` is the account the user was shown, so no other one is ever replaced.
    /// If it throws and `hasReplacement()` is false, nothing was changed.
    public func replaceCloudAccount(_ old: String) async throws -> ReplacementOutcome {
        guard hasAccountConflict, !isReplacing,
              let account = try await database.writer.read({ try AccountRecord.fetchOne($0) }), account.id != old else { return .notNeeded }
        isReplacing = true
        defer { isReplacing = false }

        // A try before this one got through, but wasn't finished.
        let current = try await cloud.accountRecord()
        if try await hasReplacement(), current?["accountID"] as? String == account.id {
            try await removeOldRecords()
            return .replaced
        }
        guard let current, current["accountID"] as? String == old else { return .changedMeanwhile }
        let records = try await cloud.allRecords().map(\.id.recordName).filter { $0 != "account" }

        let record = RecordCoder.record(for: account, recordID: recordID("account"), baseRecord: current)
        // The old account's recovery code must not stay behind.
        record["recoveryBlob"] = account.recoveryBlob
        record["encRecoveryCode"] = account.encRecoveryCode
        let replacement = Replacement(account: account.id, records: records), note = try JSONEncoder().encode(replacement)
        try await uploadEverythingAgain(newAccount: true)
        try await database.setSyncMetaValue(note, key: Self.replacementKey)
        try checkNotStopped()
        let saved = try await cloud.save(record)
        try await addTime(saved.modificationDate, of: replacement, to: note)
        await noteAccountSynced(saved)
        try await removeOldRecords()
        return .replaced
    }

    /// True if one was begun but isn't known to be finished.
    public func hasReplacement() async throws -> Bool {
        try await database.syncMetaValue(key: Self.replacementKey) != nil
    }

    /// At the start of sync: finishes one whose overwrite got through. If it didn't, it's
    /// dropped, so nothing the user gave up on happens later by itself.
    func resumeReplacement() async throws {
        guard !isReplacing, try await hasReplacement() else { return }
        isReplacing = true
        defer { isReplacing = false }
        let current = try await cloud.accountRecord()
        if let current, let id = await localAccountID(), current["accountID"] as? String == id {
            await noteAccountSynced(current)
            try await removeOldRecords()
        } else {
            try await database.removeSyncMetaValues(keys: [Self.replacementKey])
            hasAccountConflict = false // `verifyCloudAccount` looks again
        }
    }

    private func removeOldRecords() async throws {
        guard let data = try await database.syncMetaValue(key: Self.replacementKey) else { return }
        let replacement = try JSONDecoder().decode(Replacement.self, from: data)
        if replacement.account == (await localAccountID()) {
            let listed = Set(replacement.records)
            let old = try await cloud.allRecords().filter { record in
                guard record.id.recordName != "account" else { return false }
                if listed.contains(record.id.recordName) { return true }
                // Uploaded by a device with the old account after the list was made.
                guard let changed = record.changed, let replacedAt = replacement.replacedAt else { return false }
                return changed < replacedAt
            }.map(\.id)
            for start in stride(from: 0, to: old.count, by: 200) {
                try checkNotStopped() // the next engine does the rest
                try await cloud.delete(Array(old[start..<min(start + 200, old.count)]))
            }
            Self.log.info("replaced the account in iCloud, removed \(old.count) old records")
        }
        try await database.removeSyncMetaValues(keys: [Self.replacementKey])
        hasAccountConflict = false
    }

    /// Nothing else tells this time later, so it is kept even if the engine was stopped
    /// before the answer came: the only change that doesn't ask for the stop. The vault may
    /// have been replaced since, but a restore keeps the note, and no other one is changed.
    private func addTime(_ time: Date?, of replacement: Replacement, to note: Data) async throws {
        var replacement = replacement
        replacement.replacedAt = time
        let dated = try JSONEncoder().encode(replacement)
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE syncMeta SET value = ? WHERE key = ? AND value = ?", arguments: [dated, Self.replacementKey, note])
        }
    }
}

struct LiveReplacementCloud: ReplacementCloud {
    let containerIdentifier: String
    let zoneID: CKRecordZone.ID
    private var database: CKDatabase { CKContainer(identifier: containerIdentifier).privateCloudDatabase }

    func accountRecord() async throws -> CKRecord? {
        do {
            return try await database.record(for: CKRecord.ID(recordName: "account", zoneID: zoneID))
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    func save(_ record: CKRecord) async throws -> CKRecord {
        let (saved, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged)
        guard let result = saved[record.recordID] else { throw CKError(.internalError) }
        return try result.get()
    }

    func allRecords() async throws -> [(id: CKRecord.ID, changed: Date?)] {
        var all: [(id: CKRecord.ID, changed: Date?)] = [], token: CKServerChangeToken?
        while true {
            let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token, desiredKeys: [])
            for (id, result) in page.modificationResultsByID { all.append((id, try result.get().record.modificationDate)) }
            token = page.changeToken
            if !page.moreComing { return all }
        }
    }

    func delete(_ ids: [CKRecord.ID]) async throws {
        let (_, deleted) = try await database.modifyRecords(saving: [], deleting: ids, savePolicy: .ifServerRecordUnchanged, atomically: false)
        for (_, result) in deleted {
            do { try result.get() } catch let error as CKError where error.code == .unknownItem {}
        }
    }
}
