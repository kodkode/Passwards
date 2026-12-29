import Foundation
import CloudKit
import CryptoKit
import GRDB
import Synchronization
import os

/// CloudKit sync over `CKSyncEngine`. Only ciphertext crosses the wire:
/// records carry the same encrypted blobs stored locally, in one custom zone.
/// Conflicts resolve last-writer-wins by `updatedAt`; a losing item payload is
/// preserved as a local history version so no edit is ever silently lost.
public actor SyncEngine {
    public static let zoneName = "Main"
    static let stateKey = "ckStateSerialization"
    static let log = Logger(subsystem: "com.michael.passwards", category: "sync")

    public enum Status: Sendable, Equatable {
        case idle
        case syncing
        case error(String)
        case accountUnavailable
        /// iCloud holds a different Passwards account. Sync is halted so neither
        /// account overwrites the other.
        case accountConflict
    }

    typealias AccountFetcher = @Sendable () async throws -> AccountCrypto.AccountKeyRecord?
    /// Records by ID; nil for one that is gone. Leaves out what couldn't be fetched.
    typealias RecordFetcher = @Sendable ([CKRecord.ID]) async throws -> [CKRecord.ID: CKRecord?]

    /// Can't be changed any more after `stop()`. Always change it through `write` or a
    /// function that uses that, never through `writer`.
    let database: AppDatabase
    let containerIdentifier: String
    var engine: CKSyncEngine?
    private let fetchAccount: AccountFetcher
    let fetchRecords: RecordFetcher
    /// What CloudKit changes with every version of a record. Tests can't set it.
    let versionTag: @Sendable (CKRecord) -> String?
    let cloud: any ReplacementCloud
    /// Set by `stop()`, so a `start()` suspended on the network can't create an
    /// engine after its owner has let go of it. Nothing that is still arriving is stored
    /// then either: the vault may be replaced next, and it will be fetched again. `database`
    /// asks for it in every transaction, because an operation can be waiting for iCloud
    /// when the stop comes. `stop()` can't wait for those: it may be called by one.
    nonisolated let stopSign = StopSign()
    private var isStopped: Bool { stopSign.isUp }
    /// Not a property of the actor, because the transactions run outside it.
    final class StopSign: Sendable {
        private let state = Mutex(false)
        var isUp: Bool { state.withLock { $0 } }
        func raise() { state.withLock { $0 = true } }
    }
    private struct Stopped: LocalizedError {
        var errorDescription: String? { "Sync was stopped." }
    }
    /// Right before a request that changes iCloud directly. What goes through CKSyncEngine
    /// is held back in `nextRecordZoneChangeBatch`.
    func checkNotStopped() throws { if isStopped { throw Stopped() } }
    /// Sticky for this engine's lifetime: a conflict can't resolve by itself, so
    /// don't ask CloudKit again on every save. Relaunching or toggling sync retries.
    var hasAccountConflict = false
    /// See `replaceCloudAccount`.
    var isReplacing = false
    public private(set) var status: Status = .idle
    var onStatusChange: (@Sendable (Status) -> Void)?

    /// Records that failed to apply because a parent row hasn't arrived yet
    /// (e.g. item before its vault); retried after each fetch completes.
    var deferredRecords: [CKRecord] = []
    /// Records that couldn't be stored for another reason, such as a full disk.
    /// Retried after each fetch and at each sync.
    private(set) var failedRecords: [CKRecord] = []
    private(set) var failedDeletions: Set<CKRecord.ID> = []
    var hasFailures: Bool { !failedRecords.isEmpty || !failedDeletions.isEmpty }
    /// Deletions on another device that are applied when the fetch is complete. Vaults: an
    /// item moved out of one may still be on its way, and would be deleted with it. Items
    /// with an unconfirmed file: only the file's own deletion shows that it was seen.
    var heldDeletions: Set<CKRecord.ID> = []
    /// What this fetch deleted: records under it are never coming.
    private var deletedInFetch: Set<String> = []
    /// The unconfirmed uploads that the running fetch confirms once it is complete.
    private var confirming: Set<String> = []
    /// The newest state token, while something above is only in memory. Stored once
    /// that has been applied, so a quit before then fetches those changes again.
    private var unsavedState: Data?
    /// The last reason a change couldn't be uploaded, until everything pending is
    /// queued again.
    private var uploadProblem: String?
    /// The deletions made here that a complete fetch has been compared with, and when.
    /// Only these are sent, once, see `SyncEngine+Deletions`.
    var checkedDeletions: (names: Set<String>, at: ContinuousClock.Instant)?
    var deletionCheck: Task<Void, Never>?
    var deletionCheckDelay = SyncEngine.firstCheckDelay
    private var isFetching = false
    private(set) var fetchFailed = false

    var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName: Self.zoneName) }

    public init(database: AppDatabase, containerIdentifier: String) {
        self.init(database: database, containerIdentifier: containerIdentifier) {
            try await Self.fetchRemoteAccount(containerIdentifier: containerIdentifier)
        } fetchRecords: { ids in
            let results = try await CKContainer(identifier: containerIdentifier).privateCloudDatabase.records(for: ids)
            var records: [CKRecord.ID: CKRecord?] = [:]
            for (id, result) in results {
                switch result {
                case .success(let record): records[id] = .some(record)
                case .failure(let error as CKError) where error.code == .unknownItem: records[id] = .some(nil)
                case .failure: break
                }
            }
            return records
        }
    }

    init(
        database: AppDatabase, containerIdentifier: String, fetchAccount: @escaping AccountFetcher,
        fetchRecords: @escaping RecordFetcher = { _ in [:] },
        versionTag: @escaping @Sendable (CKRecord) -> String? = { $0.recordChangeTag }, cloud: (any ReplacementCloud)? = nil
    ) {
        self.database = database.changeable { [stopSign] in
            if stopSign.isUp { throw Stopped() }
        }
        self.containerIdentifier = containerIdentifier
        self.fetchAccount = fetchAccount
        self.fetchRecords = fetchRecords
        self.versionTag = versionTag
        self.cloud = cloud ?? LiveReplacementCloud(
            containerIdentifier: containerIdentifier, zoneID: CKRecordZone.ID(zoneName: Self.zoneName))
    }

    public func setStatusHandler(_ handler: @Sendable @escaping (Status) -> Void) {
        onStatusChange = handler
    }

    private func setStatus(_ new: Status) {
        guard !isStopped else { return } // the next engine speaks now
        status = new
        onStatusChange?(new)
    }

    /// Idle only when everything went through, so the app never says that it did while
    /// iCloud refused something or a change couldn't be stored here.
    func settleStatus() {
        if hasFailures {
            setStatus(.error("Some changes from iCloud couldn’t be saved on this device."))
        } else if let uploadProblem {
            setStatus(.error(uploadProblem))
        } else {
            setStatus(.idle)
        }
    }

    // MARK: Lifecycle

    public func start() async {
        guard engine == nil, !isStopped, !isReplacing else { return }
        do {
            // The old account's records must be gone before anything is fetched.
            try await resumeReplacement()
        } catch {
            return setStatus(.error(error.localizedDescription))
        }
        guard !hasAccountConflict, !isReplacing else { return }
        // Nothing may be sent or applied until we know iCloud holds this account
        // (or none): a second account would overwrite the first one's keys.
        guard await verifyCloudAccount() else { return }
        guard engine == nil, !isStopped else { return }
        Self.log.info("starting CKSyncEngine for container \(self.containerIdentifier, privacy: .public)")
        var state: CKSyncEngine.State.Serialization?
        if let data = try? await database.syncMetaValue(key: Self.stateKey) {
            state = try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }
        let container = CKContainer(identifier: containerIdentifier)
        let configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: state,
            delegate: self
        )
        let engine = CKSyncEngine(configuration)
        self.engine = engine
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        await enqueuePendingChanges()
    }

    public func stop() {
        stopSign.raise()
        engine = nil
        deletionCheck?.cancel()
    }

    public func manualSync() async {
        // A start that failed its account check (e.g. offline) is retried here.
        if engine == nil { await start() }
        guard let engine else { return }
        if hasFailures {
            await applyWaiting()
            if let unsavedState { await saveState(unsavedState) }
        }
        do {
            do {
                // What was deleted here goes out only after a fetch that began later, and
                // that counts for this send only, however it ends.
                defer { checkedDeletions = nil }
                let deletions = try await deletionsToCheck()
                if !deletions.isEmpty {
                    let wasFetching = isFetching
                    fetchFailed = false
                    try await engine.fetchChanges()
                    if wasFetching { try await engine.fetchChanges() } // the first may be the one that was running
                    guard self.engine != nil else { return }
                    await settleFetched()
                    noteChecked(deletions)
                    await queuePendingChanges()
                    guard self.engine != nil else { return }
                }
                try await engine.sendChanges()
            }
            try await engine.fetchChanges()
            // An event may have halted sync meanwhile; keep that status.
            guard self.engine != nil else { return }
            // Asks again for what couldn't be fetched when its vault or item arrived. The
            // engine only reports a fetch if something changed.
            await settleFetched()
            guard self.engine != nil else { return }
            // Only now, so an item restored on another device isn't removed as an old one.
            if !hasFailures { try await database.purgeTrash() }
            await scheduleDeletionCheck()
            settleStatus()
        } catch {
            // Signing in to iCloud queues everything again.
            if (error as? CKError)?.code != .notAuthenticated { await scheduleDeletionCheck() }
            Self.log.error("manualSync failed: \(String(describing: error), privacy: .public)")
            setStatus(.error(error.localizedDescription))
        }
    }

    /// Scans for locally pending rows and tombstones and queues them.
    public func enqueuePendingChanges() async {
        await applyVaultDeletions() // a change made here can settle one that waited
        await queuePendingChanges()
    }

    private func queuePendingChanges() async {
        guard let engine else { return }
        uploadProblem = nil // everything is tried again
        do {
            let deletions = try await deletionsToSend()
            let (hasAccount, vaultIDs, itemIDs, attachmentIDs) = try await database.writer.read { db in
                (
                    try AccountRecord.fetchCount(db) > 0,
                    try String.fetchAll(db, sql: "SELECT id FROM vault WHERE syncState = 'pending'"),
                    try String.fetchAll(db, sql: "SELECT id FROM item WHERE syncState = 'pending'"),
                    try String.fetchAll(db, sql: "SELECT id FROM attachment WHERE syncState = 'pending'")
                )
            }
            var changes: [CKSyncEngine.PendingRecordZoneChange] = []
            // Only push the account when it actually changed (vs every sync), so a
            // signed-in device whose account matches the server doesn't churn.
            if hasAccount, await accountNeedsPush() {
                changes.append(.saveRecord(recordID("account")))
            }
            changes += vaultIDs.map { .saveRecord(recordID("vault-\($0)")) }
            changes += itemIDs.map { .saveRecord(recordID("item-\($0)")) }
            changes += attachmentIDs.map { .saveRecord(recordID("attach-\($0)")) }
            changes += deletions.map { .deleteRecord(recordID($0)) }
            if !changes.isEmpty {
                engine.state.add(pendingRecordZoneChanges: changes)
            }
            await scheduleDeletionCheck()
        } catch {
            setStatus(.error(error.localizedDescription))
        }
    }

    func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    // MARK: Account record sync-state (etag + content hash)
    //
    // The account row has no `syncState`/`ckSystemFields` column, so its CloudKit
    // system fields (etag) and last-pushed content hash live in `syncMeta` (no
    // migration). The hash lets us push the account ONLY when it actually changes
    // — a freshly-signed-in device's account already matches the server, so it
    // never re-pushes (which previously failed forever with "record already
    // exists"). The etag lets a genuine change UPDATE instead of INSERT.

    private static let accountSystemFieldsKey = "accountSystemFields"
    private static let accountPushedHashKey = "accountPushedHash"

    private static let verifiedAccountKey = "cloudAccountVerified"

    private func currentAccountHash() async -> Data? {
        guard let account = try? await database.writer.read({ try AccountRecord.fetchOne($0) }) else { return nil }
        return Self.hash(account.keyRecord)
    }

    private static func hash(_ account: AccountCrypto.AccountKeyRecord) -> Data {
        var hasher = SHA256()
        hasher.update(data: Data(account.accountID.utf8))
        hasher.update(data: Data(account.email.utf8))
        hasher.update(data: account.kdfSalt)
        hasher.update(data: Data(String(account.kdfIterations).utf8))
        hasher.update(data: account.encMasterKey)
        hasher.update(data: Data([account.recoveryEnabled ? 1 : 0]))
        if let blob = account.recoveryBlob { hasher.update(data: blob) }
        if let code = account.encRecoveryCode { hasher.update(data: code) }
        return Data(hasher.finalize())
    }

    /// True when the account row holds a change CloudKit hasn't confirmed. With no
    /// marker and no recorded push (a fresh sign-in) the server copy is current.
    private func hasUnpushedAccountChange() async -> Bool {
        if let marker = try? await database.syncMetaValue(key: AppDatabase.accountLocallyChangedKey), !marker.isEmpty {
            return true
        }
        guard let pushed = (try? await database.syncMetaValue(key: Self.accountPushedHashKey)) ?? nil else { return false }
        return await currentAccountHash() != pushed
    }

    func accountNeedsPush() async -> Bool {
        guard let current = await currentAccountHash() else { return false }
        let pushed = (try? await database.syncMetaValue(key: Self.accountPushedHashKey)) ?? nil
        return current != pushed
    }

    private func accountBaseRecord() async -> CKRecord? {
        guard let data = (try? await database.syncMetaValue(key: Self.accountSystemFieldsKey)) ?? nil else { return nil }
        return RecordCoder.unarchiveSystemFields(data)
    }

    /// Records what CloudKit now holds: the record's system fields (etag, for the
    /// next UPDATE) and its content hash (so we don't push again until the account
    /// changes). Hashes the RECORD, not the local row, so a change made while a
    /// save was in flight still counts as unpushed.
    func noteAccountSynced(_ record: CKRecord) async {
        await noteAccountEtag(record)
        guard let synced = RecordCoder.accountKeyRecord(from: record) else { return }
        let hash = Self.hash(synced)
        try? await database.setSyncMetaValue(hash, key: Self.accountPushedHashKey)
        if await currentAccountHash() == hash {
            try? await database.removeSyncMetaValues(keys: [AppDatabase.accountLocallyChangedKey])
        }
    }

    private func noteAccountEtag(_ record: CKRecord) async {
        try? await database.setSyncMetaValue(RecordCoder.archiveSystemFields(record), key: Self.accountSystemFieldsKey)
    }

    // MARK: Account identity

    func localAccountID() async -> String? {
        (try? await database.writer.read { try AccountRecord.fetchOne($0)?.id }) ?? nil
    }

    /// Checks that iCloud holds this device's account, or none. The answer is
    /// remembered, so later launches can start sync offline.
    func verifyCloudAccount() async -> Bool {
        guard let localID = await localAccountID() else { return true }
        let marker = Data(localID.utf8)
        if (try? await database.syncMetaValue(key: Self.verifiedAccountKey)) == marker { return true }
        do {
            let remote = try await fetchAccount()
            if let remote, remote.accountID != localID {
                await haltForAccountConflict()
                return false
            }
            if remote == nil, try await database.syncMetaValue(key: Self.accountPushedHashKey) != nil {
                // Uploaded once, but not to the iCloud account now signed in.
                guard engine == nil else {
                    await switchCloudAccount()
                    return false
                }
                try await uploadEverythingAgain(newAccount: true)
            }
            try await database.setSyncMetaValue(marker, key: Self.verifiedAccountKey)
            return true
        } catch let error as CKError where error.code == .notAuthenticated {
            setStatus(.accountUnavailable)
        } catch {
            setStatus(.error(error.localizedDescription))
        }
        return false
    }

    private func isForeignAccount(_ record: CKRecord) async -> Bool {
        guard record.recordType == "Account",
              let incoming = RecordCoder.accountKeyRecord(from: record),
              let localID = await localAccountID() else { return false }
        return incoming.accountID != localID
    }

    /// Stops syncing and forgets everything learned from the other account's zone.
    func haltForAccountConflict() async {
        Self.log.error("iCloud holds a different account; sync halted")
        hasAccountConflict = true
        engine = nil
        forgetFetch()
        try? await database.removeSyncMetaValues(keys: Self.accountKeys)
        setStatus(.accountConflict)
    }

    /// Everything in `syncMeta` that is about one iCloud account.
    private static let accountKeys = [stateKey, accountSystemFieldsKey, accountPushedHashKey, verifiedAccountKey, waitingKey, waitingDeletionsKey]

    private func forgetFetch() {
        deferredRecords = []
        failedRecords = []
        failedDeletions = []
        heldDeletions = []
        deletedInFetch = []
        confirming = []
        checkedDeletions = nil
        unsavedState = nil
    }

    /// iCloud has none of this device's data (any more), so all of it has to be uploaded
    /// again. `newAccount`: because it is another iCloud account.
    func uploadEverythingAgain(newAccount: Bool) async throws {
        if newAccount { forgetFetch() }
        try await database.write { db in
            try db.execute(sql: "UPDATE vault SET syncState = 'pending', ckSystemFields = NULL")
            try db.execute(sql: "UPDATE item SET syncState = 'pending', ckSystemFields = NULL")
            try db.execute(sql: "UPDATE attachment SET syncState = 'pending' WHERE syncState = 'synced'")
            for key in newAccount ? Self.accountKeys : [Self.accountSystemFieldsKey, Self.accountPushedHashKey] {
                try db.execute(sql: "DELETE FROM syncMeta WHERE key = ?", arguments: [key])
            }
            // All of it is unsent again.
            for name in try Self.unconfirmedUploads(db) { try Self.setUnconfirmed(db, upload: name, false) }
        }
    }

    private static let cloudUserKey = "cloudUser"

    /// Remembers which iCloud account this device syncs with. True if it was another one.
    func noteCloudUser(_ id: String) async throws -> Bool {
        let stored = try await database.syncMetaValue(key: Self.cloudUserKey), new = Data(id.utf8)
        if stored != new { try await database.setSyncMetaValue(new, key: Self.cloudUserKey) }
        return stored != nil && stored != new
    }

    /// Starts over with the iCloud account now signed in.
    private func switchCloudAccount() async {
        engine = nil
        do {
            try await uploadEverythingAgain(newAccount: true)
            setStatus(.accountUnavailable)
            Task { await manualSync() } // not awaited: this runs inside an event
        } catch {
            setStatus(.error(error.localizedDescription))
        }
    }

    // MARK: New-device bootstrap

    /// Fetches the account key record directly (no sync engine), for the
    /// "sign in to existing account" flow on a fresh machine.
    public static func fetchRemoteAccount(containerIdentifier: String) async throws -> AccountCrypto.AccountKeyRecord? {
        let container = CKContainer(identifier: containerIdentifier)
        let db = container.privateCloudDatabase
        let id = CKRecord.ID(recordName: "account", zoneID: CKRecordZone.ID(zoneName: zoneName))
        do {
            // Bounded: this runs during app launch and onboarding, which must not
            // hang on a bad connection.
            let configuration = CKOperation.Configuration()
            configuration.qualityOfService = .userInitiated
            configuration.timeoutIntervalForRequest = 10
            configuration.timeoutIntervalForResource = 15
            let record = try await db.configuredWith(configuration: configuration) { db in
                try await db.record(for: id)
            }
            return RecordCoder.accountKeyRecord(from: record)
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }
}

// MARK: - CKSyncEngineDelegate

extension SyncEngine: CKSyncEngineDelegate {
    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // Ignore late events from an engine that was stopped or halted, so it
        // can't write its state token back.
        guard syncEngine === engine else { return }
        switch event {
        case .stateUpdate(let stateUpdate):
            if let data = try? JSONEncoder().encode(stateUpdate.stateSerialization) { await saveState(data) }

        case .accountChange(let change):
            switch change.changeType {
            case .signIn(let user):
                if (try? await noteCloudUser(user.recordName)) == true {
                    await switchCloudAccount()
                    return
                }
                guard await verifyCloudAccount() else {
                    if engine === syncEngine { engine = nil }
                    return
                }
                setStatus(.idle)
                await enqueuePendingChanges()
            case .signOut(let user):
                _ = try? await noteCloudUser(user.recordName)
                // The next sign-in may be a different iCloud account: re-check.
                try? await database.removeSyncMetaValues(keys: [Self.verifiedAccountKey])
                setStatus(.accountUnavailable)
            case .switchAccounts(_, let user):
                _ = try? await noteCloudUser(user.recordName)
                await switchCloudAccount()
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions where deletion.zoneID == zoneID {
                // Zone removed remotely: re-create and re-push everything.
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
                try? await uploadEverythingAgain(newAccount: false)
                await enqueuePendingChanges()
            }

        case .fetchedRecordZoneChanges(let changes):
            // Check before applying anything, so another account's vaults and
            // items in the same batch never reach the database.
            for modification in changes.modifications where await isForeignAccount(modification.record) {
                await haltForAccountConflict()
                return
            }
            await applyFetched(changes.modifications.map(\.record), deletions: changes.deletions.map(\.recordID))

        case .didFetchRecordZoneChanges(let result):
            guard result.zoneID == zoneID else { break }
            if result.error == nil {
                await finishFetch()
            } else {
                confirming = []
                fetchFailed = true
            }

        case .sentRecordZoneChanges(let sent):
            Self.log.info("sent: \(sent.savedRecords.count) saved, \(sent.failedRecordSaves.count) failed, \(sent.deletedRecordIDs.count) deleted")
            for save in sent.savedRecords {
                if save.recordID.recordName == "account" {
                    await noteAccountSynced(save)
                }
                await markSynced(save)
            }
            // Already gone from iCloud counts as deleted.
            let gone = sent.failedRecordDeletes.filter { [.unknownItem, .zoneNotFound].contains($0.value.code) }
            if await noteDeleted(sent.deletedRecordIDs + gone.keys) { await queuePendingChanges() }
            for (recordID, error) in sent.failedRecordDeletes where gone[recordID] == nil { noteUploadProblem(error) }
            for failure in sent.failedRecordSaves {
                await handleSaveFailure(failure, syncEngine: syncEngine)
            }
            // A vault or item that iCloud no longer has was probably deleted on another
            // device. Fetch that deletion first, and upload again only what is still
            // here after it; otherwise a rename would bring a deleted vault back.
            let missing = sent.failedRecordSaves
                .filter { $0.error.code == .unknownItem && Self.etagRow($0.record.recordID.recordName) != nil }
                .map(\.record.recordID)
            if !missing.isEmpty {
                // Not awaited: a fetch can't finish while this event is being handled.
                Task {
                    do { try await syncEngine.fetchChanges() } catch { return } // still pending, so tried again later
                    guard syncEngine === self.engine else { return }
                    for recordID in missing where !heldDeletions.contains(recordID) { await recreate(recordID) }
                }
            }

        case .willSendChanges:
            setStatus(.syncing)

        case .willFetchChanges:
            setStatus(.syncing)
            isFetching = true
            await beginFetch()

        case .didFetchChanges:
            isFetching = false
            settleStatus()

        case .didSendChanges:
            settleStatus()

        default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        guard syncEngine === engine else { return nil }
        var pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        // The stored state can hold deletions from before a quit, or from when it was offline.
        let deletions = await Set((try? deletionsToSend()) ?? [])
        let unchecked = pending.filter {
            if case .deleteRecord(let id) = $0 { !deletions.contains(id.recordName) } else { false }
        }
        if !unchecked.isEmpty {
            syncEngine.state.remove(pendingRecordZoneChanges: unchecked)
            pending.removeAll { unchecked.contains($0) }
            await scheduleDeletionCheck()
        }
        guard !pending.isEmpty else { return nil }
        // Send the account by itself first: if it turns out to conflict with
        // another account, no vault or item has been uploaded yet.
        let account = CKSyncEngine.PendingRecordZoneChange.saveRecord(recordID("account"))
        if pending.contains(account) {
            if await buildRecord(recordName: "account") != nil {
                pending = [account]
            } else {
                // Unbuildable: drop it rather than hold up everything else.
                syncEngine.state.remove(pendingRecordZoneChanges: [account])
                pending.removeAll { $0 == account }
                guard !pending.isEmpty else { return nil }
            }
        }

        let batch = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { [weak self] recordID in
            await self?.buildRecord(recordName: recordID.recordName)
        }
        // It may hold what was read from another vault, or delete what that one has.
        guard !isStopped else { return nil }
        useCheck(for: batch?.recordIDsToDelete.map(\.recordName) ?? []) // each batch is one request
        return batch
    }

    // MARK: Building outgoing records

    /// Nil after a stop: what was read may be of a restored vault, and only the next engine
    /// knows whether that one may be sent.
    func buildRecord(recordName: String) async -> CKRecord? {
        let record = await currentRecord(recordName)
        return isStopped ? nil : record
    }

    private func currentRecord(_ recordName: String) async -> CKRecord? {
        do {
            if recordName == "account" {
                guard let account = try await database.writer.read({ try AccountRecord.fetchOne($0) }) else { return nil }
                return RecordCoder.record(for: account, recordID: recordID(recordName), baseRecord: await accountBaseRecord())
            }
            if let id = recordName.dropPrefixOrNil("vault-") {
                guard let vault = try await database.writer.read({ db in
                    try Self.waitingVaultDeletions(db).contains(recordName) ? nil : VaultRecord.fetchOne(db, key: id)
                }) else { return nil }
                return RecordCoder.record(for: vault, recordID: recordID(recordName), baseRecord: archivedRecord(vault.ckSystemFields))
            }
            if let id = recordName.dropPrefixOrNil("item-") {
                // Nothing goes into a vault that iCloud no longer has.
                guard let item = try await database.writer.read({ db in
                    let item = try ItemRecord.fetchOne(db, key: id)
                    return try item.flatMap { try Self.isWaiting(db, itemID: $0.id) ? nil : $0 }
                }) else { return nil }
                return RecordCoder.record(for: item, recordID: recordID(recordName), baseRecord: archivedRecord(item.ckSystemFields))
            }
            if let id = recordName.dropPrefixOrNil("attach-") {
                // Only files a saved item uses; and a record without its file is no use to anyone.
                // Nor one for an item that has to wait, see above.
                let attachment = try await database.writer.read { db in
                    let attachment = try AttachmentRecord.fetchOne(db, key: id)
                    return try attachment.flatMap { try Self.isWaiting(db, itemID: $0.itemId) ? nil : $0 }
                }
                guard let attachment, ["pending", "synced"].contains(attachment.syncState) else { return nil }
                let fileURL = try attachmentFileURL(id)
                guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
                return RecordCoder.record(for: attachment, recordID: recordID(recordName), fileURL: fileURL)
            }
        } catch {
            setStatus(.error(error.localizedDescription))
        }
        return nil
    }

    private func attachmentFileURL(_ id: String) throws -> URL {
        // Defense in depth: `id` ultimately comes from a CloudKit recordName.
        // Require a canonical UUID (no `/`, no `..`) and verify the resolved
        // path stays inside the Attachments directory before any file op.
        guard UUID(uuidString: id) != nil else { throw AttachmentPathError.invalidID }
        let directory = database.attachmentsDirectory
        let destination = directory.appendingPathComponent(id)
        guard destination.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/") else {
            throw AttachmentPathError.invalidID
        }
        return destination
    }

    private func archivedRecord(_ data: Data?) -> CKRecord? {
        guard let data else { return nil }
        return RecordCoder.unarchiveSystemFields(data)
    }

    // MARK: Applying incoming records

    func saveState(_ data: Data) async {
        guard deferredRecords.isEmpty, !hasFailures, heldDeletions.isEmpty else {
            unsavedState = data
            return
        }
        unsavedState = nil
        try? await database.setSyncMetaValue(data, key: Self.stateKey)
    }

    /// Applies one batch. A fetch can take several, and CloudKit doesn't promise that
    /// a vault comes before its items.
    func applyFetched(_ records: [CKRecord], deletions: [CKRecord.ID]) async {
        let order = ["Account", "Vault", "Item", "Attachment"]
        for type in order {
            for record in records where record.recordType == type {
                heldDeletions.remove(record.recordID) // there again
                forgetWaitingCopies(of: record.recordID)
                await applyRemoteRecord(record)
            }
        }
        for recordID in deletions {
            forgetWaitingCopies(of: recordID)
            deletedInFetch.insert(recordID.recordName)
            if await isHeld(deletion: recordID.recordName) {
                heldDeletions.insert(recordID)
            } else {
                await applyRemoteDeletion(recordID)
            }
        }
        // An item deleted elsewhere can leave tombstones for files only this device knew.
        // Vault deletions that wait stay as they are until the fetch is complete.
        if !deletions.isEmpty { await queuePendingChanges() }
    }

    /// See `heldDeletions`.
    private func isHeld(deletion name: String) async -> Bool {
        if name.hasPrefix("vault-") { return true }
        guard let id = name.dropPrefixOrNil("item-") else { return false }
        return (try? await database.writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM item WHERE id = ? AND \(Self.hasUnconfirmedFile))", arguments: [id])
        }) ?? true
    }

    /// Something newer arrived, which an older copy must not replace later.
    private func forgetWaitingCopies(of recordID: CKRecord.ID) {
        deferredRecords.removeAll { $0.recordID == recordID }
        failedRecords.removeAll { $0.recordID == recordID }
        failedDeletions.remove(recordID)
    }

    /// Everything has been fetched: settles what had to wait for that.
    func finishFetch() async {
        await applyWaiting()
        let deletions = heldDeletions
        heldDeletions = []
        await settleFetched(deletions)
        await confirmUploads()
    }

    /// Moves first, then the deletion of the vaults the items were in.
    func settleFetched(_ deletions: Set<CKRecord.ID> = []) async {
        await keepOrphans()
        // A vault's contents can leave tombstones too, see `applyFetched`.
        let items = deletions.filter { $0.recordName.hasPrefix("item-") } // before their vault
        for recordID in items { await applyRemoteDeletion(recordID) }
        let isSettled = await applyVaultDeletions(deletions.subtracting(items))
        if isSettled || !items.isEmpty { await queuePendingChanges() }
        if let unsavedState { await saveState(unsavedState) }
    }

    /// Tries again to store what couldn't be yet.
    private func applyWaiting() async {
        let (records, deletions) = (failedRecords, failedDeletions)
        failedRecords = []
        failedDeletions = []
        for record in records { await applyRemoteRecord(record) }
        let vaults = deletions.filter { $0.recordName.hasPrefix("vault-") }
        for recordID in deletions.subtracting(vaults) { await applyRemoteDeletion(recordID) }
        for _ in 0..<3 where !deferredRecords.isEmpty {
            let batch = deferredRecords
            deferredRecords = []
            for record in batch { await applyRemoteRecord(record) }
        }
        for recordID in vaults { await applyRemoteDeletion(recordID) } // once it's known what still waits
        if !vaults.isEmpty { await queuePendingChanges() }
    }

    // MARK: Uploads that no fetch has confirmed yet
    //
    // iCloud also accepts an item for a vault that another device has deleted. Until a
    // fetch that began after the upload is complete, this device can't know, so the item
    // counts as unsent when its vault's deletion arrives. The same goes for a file, also
    // when its item's deletion arrives. That is stored together with "synced", one
    // `syncMeta` row per record, because the app can quit in between.

    private static let unconfirmedPrefix = "unconfirmedUpload:"

    static func unconfirmedUploads(_ db: Database) throws -> Set<String> {
        try Set(String.fetchAll(db, sql: "SELECT key FROM syncMeta WHERE key GLOB ?", arguments: [unconfirmedPrefix + "*"])
            .map { String($0.dropFirst(unconfirmedPrefix.count)) })
    }

    private static func setUnconfirmed(_ db: Database, upload name: String, _ isUnconfirmed: Bool) throws {
        if isUnconfirmed {
            try AppDatabase.setSyncMetaValue(db, Data(), key: unconfirmedPrefix + name)
        } else {
            try db.execute(sql: "DELETE FROM syncMeta WHERE key = ?", arguments: [unconfirmedPrefix + name])
        }
    }

    /// SQL conditions for a row of `item`.
    private static let isUnconfirmed = "EXISTS (SELECT 1 FROM syncMeta WHERE key = '\(unconfirmedPrefix)item-' || item.id)"
    private static let hasUnconfirmedFile = """
        EXISTS (SELECT 1 FROM attachment JOIN syncMeta ON key = '\(unconfirmedPrefix)attach-' || attachment.id
        WHERE itemId = item.id AND attachment.syncState = 'synced')
        """

    /// Only what was uploaded before a fetch began can be confirmed by it.
    func beginFetch() async {
        fetchFailed = false
        confirming = (try? await database.writer.read(Self.unconfirmedUploads)) ?? []
    }

    /// The fetch is complete and its deletions are applied, so these uploads are in vaults
    /// that iCloud has. Except where that isn't settled: the vault's deletion still waits
    /// or failed, or the vault itself has to be uploaded again.
    private func confirmUploads() async {
        let names = confirming
        confirming = []
        guard failedDeletions.isEmpty, !names.isEmpty else { return }
        try? await database.write { db in
            let waiting = try Self.waitingVaultDeletions(db)
            for name in names {
                let itemID = try name.dropPrefixOrNil("item-")
                    ?? String.fetchOne(db, sql: "SELECT itemId FROM attachment WHERE id = ?", arguments: [name.dropPrefixOrNil("attach-")])
                let vault = try Row.fetchOne(
                    db, sql: "SELECT id, ckSystemFields IS NOT NULL AS isInCloud FROM vault WHERE id = (SELECT vaultId FROM item WHERE id = ?)",
                    arguments: [itemID])
                if let vault, waiting.contains("vault-\(vault["id"] as String)") || !(vault["isInCloud"] as Bool) { continue }
                try Self.setUnconfirmed(db, upload: name, false)
            }
        }
    }

    // MARK: Vault deletions that wait for an item
    //
    // Another device moved an item to a vault that isn't here yet, or the move couldn't
    // be stored, and then deleted the old vault. Here the item is still in it, so the
    // deletion waits, and nothing of that vault is uploaded meanwhile. It is stored,
    // because CloudKit doesn't send it again.

    private static let waitingDeletionsKey = "vaultDeletionsWaitingForItems"

    /// The record names of those vaults.
    static func waitingVaultDeletions(_ db: Database) throws -> Set<String> {
        guard let data = try Data.fetchOne(db, sql: "SELECT value FROM syncMeta WHERE key = ?", arguments: [waitingDeletionsKey]) else { return [] }
        return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    /// Whether the item is in such a vault. Then it isn't uploaded, and its files aren't
    /// either: iCloud would have them without the item, and nothing here would show that.
    private static func isWaiting(_ db: Database, itemID: String) throws -> Bool {
        let vaultID = try String.fetchOne(db, sql: "SELECT vaultId FROM item WHERE id = ?", arguments: [itemID])
        return try vaultID.map { try waitingVaultDeletions(db).contains("vault-\($0)") } ?? false
    }

    private static func setWaiting(_ db: Database, vaultDeletion name: String, _ isWaiting: Bool) throws {
        var waiting = try waitingVaultDeletions(db)
        guard waiting.contains(name) != isWaiting else { return }
        if isWaiting { waiting.insert(name) } else { waiting.remove(name) }
        try AppDatabase.setSyncMetaValue(db, JSONEncoder().encode(waiting), key: waitingDeletionsKey)
    }

    /// Applies `new` ones and tries those that waited again. True if any is settled.
    @discardableResult
    private func applyVaultDeletions(_ new: Set<CKRecord.ID> = []) async -> Bool {
        func waiting() async -> Set<String> { (try? await database.writer.read(Self.waitingVaultDeletions)) ?? [] }
        let all = await Set(waiting().map(recordID)).union(new)
        guard !all.isEmpty else { return false }
        for recordID in all { await applyRemoteDeletion(recordID) }
        return await !waiting().isSuperset(of: all.map(\.recordName))
    }

    /// The items iCloud has a newer version of that isn't stored here, with the vault it is in.
    private static func moves(_ db: Database, from vaultID: String, unstored: [CKRecord]) throws -> [String: String] {
        var waiting = try waitingRecords(db)
        for record in unstored { waiting[record.recordID.recordName] = parent(of: record) }
        let items = try Set(String.fetchAll(db, sql: "SELECT 'item-' || id FROM item WHERE vaultId = ?", arguments: [vaultID]))
        return waiting.filter { items.contains($0.key) && $0.value != "vault-\(vaultID)" }
    }

    // MARK: Records fetched before their vault or item
    //
    // The parent may be uploaded later than its contents, and an attachment later than
    // its record. CloudKit doesn't send the contents again then, so their names are
    // kept, and fetched once the parent is here.

    private static let waitingKey = "recordsWaitingForParent"

    /// Record name → its parent's.
    static func waitingRecords(_ db: Database) throws -> [String: String] {
        guard let data = try Data.fetchOne(db, sql: "SELECT value FROM syncMeta WHERE key = ?", arguments: [waitingKey]) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func setWaitingRecords(_ db: Database, _ waiting: [String: String]) throws {
        try AppDatabase.setSyncMetaValue(db, JSONEncoder().encode(waiting), key: waitingKey)
    }

    static func parent(of record: CKRecord) -> String? {
        (record["vaultId"] as? String).map { "vault-\($0)" } ?? (record["itemId"] as? String).map { "item-\($0)" }
    }

    private func keepOrphans() async {
        let orphans = deferredRecords
        do {
            var stored = try await database.writer.read(Self.waitingRecords)
            var waiting = stored
            for record in orphans { waiting[record.recordID.recordName] = Self.parent(of: record) }
            waiting = waiting.filter { !deletedInFetch.contains($0.key) && !deletedInFetch.contains($0.value) }
            // One that arrives can be the parent of another, so ask until nothing is left to ask for.
            var asked = Set(orphans.map(\.recordID.recordName))
            while true {
                var ready: [String] = []
                for (name, parent) in waiting where !asked.contains(name) {
                    if await isHere(parent) { ready.append(name) }
                }
                guard !ready.isEmpty else { break }
                asked.formUnion(ready)
                await fetchAgain(ready, waiting: &waiting)
                // An item whose deletion was taken back asks for its files.
                let added = try await database.writer.read(Self.waitingRecords).filter { stored[$0.key] == nil && !asked.contains($0.key) }
                stored.merge(added) { $1 }
                waiting.merge(added) { $1 }
            }
            if waiting != stored {
                let (stored, new) = (stored, waiting)
                try await database.write { db in
                    // Only what changed here: others may have been added meanwhile.
                    var all = try Self.waitingRecords(db)
                    for name in Set(stored.keys).union(new.keys) where stored[name] != new[name] { all[name] = new[name] }
                    try Self.setWaitingRecords(db, all)
                }
            }
            let kept = Set(orphans.map(\.recordID))
            deferredRecords.removeAll { kept.contains($0.recordID) }
            deletedInFetch = []
        } catch {
            // They stay deferred, which keeps the token back, so they are fetched again
            // after a relaunch.
            Self.log.error("couldn't store the waiting records: \(String(describing: error), privacy: .public)")
        }
    }

    private func fetchAgain(_ names: [String], waiting: inout [String: String]) async {
        for start in stride(from: 0, to: names.count, by: 200) {
            let ids = names[start..<min(start + 200, names.count)].map(recordID)
            guard let found = try? await fetchRecords(ids) else { return } // tried again at the next sync
            for (id, record) in found {
                if let record { await applyRemoteRecord(record) }
                // Still not stored: keep the name, or it would be lost after a relaunch.
                let isLeft = (deferredRecords + failedRecords).contains { $0.recordID == id }
                waiting[id.recordName] = isLeft ? record.flatMap(Self.parent) : nil
                deferredRecords.removeAll { $0.recordID == id }
            }
        }
    }

    private func isHere(_ recordName: String) async -> Bool {
        let tables = [("vault-", "vault"), ("item-", "item"), ("attach-", "attachment")]
        guard let (prefix, table) = tables.first(where: { recordName.hasPrefix($0.0) }) else { return false }
        let id = String(recordName.dropFirst(prefix.count))
        return (try? await database.writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM \(table) WHERE id = ?)", arguments: [id])
        }) ?? nil ?? false
    }

    func applyRemoteRecord(_ record: CKRecord) async {
        do {
            if try await isDeletedHere(record) { return }
            switch record.recordType {
            case "Account":
                guard let incoming = RecordCoder.accountKeyRecord(from: record) else { return }
                guard await !isForeignAccount(record) else {
                    await haltForAccountConflict()
                    return
                }
                if await hasUnpushedAccountChange() {
                    // This device changed the password or recovery code and hasn't
                    // pushed it yet. Adopting the server's copy would silently
                    // bring the old password back, so keep ours and push it on
                    // top of the server's etag.
                    await noteAccountEtag(record)
                    if await accountNeedsPush() {
                        engine?.state.add(pendingRecordZoneChanges: [.saveRecord(recordID("account"))])
                    }
                    return
                }
                // Adopt on bootstrap, or a password change that re-wrapped the
                // master key. The prior key material is backed up first so an
                // unauthenticated/rolled-back record can't lock the user out.
                try await database.adoptRemoteAccount(incoming)
                // Remember the server's etag + that we now match it, so we don't
                // try to re-insert this account record.
                await noteAccountSynced(record)

            case "Vault":
                guard var incoming = RecordCoder.vaultRecord(from: record) else { return }
                incoming.ckSystemFields = RecordCoder.archiveSystemFields(record)
                let vault = incoming
                let wasWaiting = try await database.write { db in
                    let wasWaiting = try Self.waitingVaultDeletions(db).contains("vault-\(vault.id)")
                    try Self.setWaiting(db, vaultDeletion: "vault-\(vault.id)", false) // there again
                    if let local = try VaultRecord.fetchOne(db, key: vault.id), local.syncState == "pending",
                       (local.updatedAt ?? .distantPast) > (vault.updatedAt ?? .distantPast) {
                        // The local rename wins and stays pending. Keep the server's
                        // etag so the next push updates its record.
                        try db.execute(
                            sql: "UPDATE vault SET ckSystemFields = ? WHERE id = ?",
                            arguments: [vault.ckSystemFields, vault.id]
                        )
                    } else {
                        try vault.save(db)
                    }
                    return wasWaiting
                }
                if wasWaiting { await queuePendingChanges() } // its contents may be sent now

            case "Item":
                guard let incoming = RecordCoder.itemRecord(from: record) else { return }
                let systemFields = RecordCoder.archiveSystemFields(record)
                let name = record.recordID.recordName
                try await database.write { db in
                    var waiting = try Self.waitingRecords(db)
                    if waiting.removeValue(forKey: name) != nil { try Self.setWaitingRecords(db, waiting) } // this one is newer
                    if let local = try ItemRecord.fetchOne(db, key: incoming.id) {
                        let intoDeletedVault = try AppDatabase.hasTombstone(db, "vault-\(incoming.vaultId)")
                        if intoDeletedVault || (local.syncState == "pending" && local.updatedAt > incoming.updatedAt) {
                            // Local wins; remote payload preserved as history.
                            let version = ItemVersionRecord(
                                id: nil,
                                itemId: incoming.id,
                                versionNumber: incoming.contentVersion,
                                encOverview: incoming.encOverview,
                                encDetails: incoming.encDetails,
                                editedAt: incoming.updatedAt
                            )
                            try version.insert(db)
                            // Keep local pending so it pushes over the top.
                            try db.execute(
                                sql: "UPDATE item SET ckSystemFields = ?, syncState = 'pending' WHERE id = ?",
                                arguments: [systemFields, incoming.id]
                            )
                        } else {
                            if local.encDetails != incoming.encDetails {
                                let version = ItemVersionRecord(
                                    id: nil,
                                    itemId: local.id,
                                    versionNumber: local.contentVersion,
                                    encOverview: local.encOverview,
                                    encDetails: local.encDetails,
                                    editedAt: local.updatedAt
                                )
                                try version.insert(db)
                            }
                            var updated = incoming
                            updated.syncState = "synced"
                            updated.ckSystemFields = systemFields
                            try updated.save(db)
                        }
                    } else {
                        var new = incoming
                        new.syncState = "synced"
                        new.ckSystemFields = systemFields
                        try new.insert(db)
                    }
                }

            case "Attachment":
                guard let attachment = RecordCoder.attachmentRecord(from: record) else { return }
                let dest = try attachmentFileURL(attachment.id)
                let data = (record["asset"] as? CKAsset)?.fileURL.flatMap { try? Data(contentsOf: $0) }
                if data == nil, !FileManager.default.fileExists(atPath: dest.path) {
                    deferredRecords.append(record) // of no use without its file, so asked for again
                    return
                }
                try await database.write { db in
                    // In the transaction, so that no restore can be under way.
                    if let data {
                        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try data.write(to: dest, options: .atomic)
                    }
                    var record = attachment
                    record.syncState = "synced"
                    try record.save(db)
                }

            default:
                break
            }
        } catch let dbError as DatabaseError where dbError.resultCode == .SQLITE_CONSTRAINT {
            deferredRecords.append(record)
        } catch is Stopped {
            // The next engine fetches it again.
        } catch {
            Self.log.error("couldn't store \(record.recordID.recordName, privacy: .public): \(String(describing: error), privacy: .public)")
            failedRecords.append(record)
        }
    }

    func applyRemoteDeletion(_ recordID: CKRecord.ID) async {
        do {
            try await deleteLocally(recordID)
        } catch is Stopped {
            // See above.
        } catch {
            Self.log.error("couldn't delete \(recordID.recordName, privacy: .public): \(String(describing: error), privacy: .public)")
            failedDeletions.insert(recordID)
        }
        await requeueIfPending(recordID)
    }

    private func deleteLocally(_ recordID: CKRecord.ID) async throws {
        let name = recordID.recordName
        let unstored = (deferredRecords + failedRecords).filter { $0.recordType == "Item" }
        try await database.delete { db in
            var files: [String] = []
            // Whoever deleted it had fetched before, and would have kept what it hadn't seen.
            try Self.setUnconfirmed(db, upload: name, false)
            if let id = name.dropPrefixOrNil("item-") {
                if try Self.unsentItems(db, "id = ?", id).contains(id) {
                    // An edit or file iCloud hasn't seen is worth more than the deletion,
                    // unless the item was in the trash here too.
                    try db.execute(sql: "UPDATE item SET syncState = 'pending', ckSystemFields = NULL WHERE id = ?", arguments: [id])
                } else if try ItemRecord.exists(db, key: id) {
                    files = try AppDatabase.deleteItems(db, ids: [id])
                }
            } else if let id = name.dropPrefixOrNil("vault-") {
                let moves = try Self.moves(db, from: id, unstored: unstored)
                try Self.setWaiting(db, vaultDeletion: name, !moves.isEmpty)
                if !moves.isEmpty {
                    // Those only in memory would be forgotten by a relaunch.
                    try Self.setWaitingRecords(db, Self.waitingRecords(db).merging(moves) { $1 })
                    return []
                }
                if try VaultRecord.exists(db, key: id), try VaultRecord.fetchCount(db) == 1 {
                    // Two devices each deleted a different one of the last two vaults.
                    // There must always be one, so it comes back, without its items.
                    try db.execute(sql: "UPDATE vault SET syncState = 'pending', ckSystemFields = NULL WHERE id = ?", arguments: [id])
                    return []
                }
                // Leaves tombstones for its contents: this device may have uploaded
                // items that the deleting one never knew about.
                let items = try Set(String.fetchAll(db, sql: "SELECT id FROM item WHERE vaultId = ?", arguments: [id]))
                let kept = try Self.unsentItems(db, "vaultId = ?", id, or: Self.isUnconfirmed)
                if kept.isEmpty {
                    files = try AppDatabase.deleteVault(db, id: id)
                } else {
                    // What iCloud hadn't seen is worth more than the deletion. It can't be
                    // moved while locked, so the vault comes back, with nothing else in it.
                    files = try AppDatabase.deleteItems(db, ids: items.subtracting(kept).sorted())
                    try db.execute(sql: "UPDATE vault SET syncState = 'pending', ckSystemFields = NULL WHERE id = ?", arguments: [id])
                }
            } else if let id = name.dropPrefixOrNil("attach-") {
                // History isn't synced, so an older version here may still need the
                // file. `AttachmentStore.removeDropped` decides once unlocked.
                try db.execute(
                    sql: "UPDATE attachment SET syncState = ? WHERE id = ?", arguments: [AttachmentRecord.dropped, id])
            }
            try AppDatabase.removeTombstones(db, [name])
            return files
        }
    }

    /// The items with a change or file that iCloud hasn't seen, except those in the trash.
    private static func unsentItems(_ db: Database, _ filter: String, _ id: String, or uploaded: String = "FALSE") throws -> Set<String> {
        try Set(String.fetchAll(db, sql: """
            SELECT id FROM item WHERE \(filter) AND trashedAt IS NULL
            AND (syncState = 'pending' OR id IN (SELECT itemId FROM attachment WHERE syncState = 'pending')
                OR \(hasUnconfirmedFile) OR \(uploaded))
            """, arguments: [id]))
    }

    /// Records that CloudKit accepted `record`: keeps the new etag, and marks the
    /// row synced unless it changed again while the save was in flight.
    func markSynced(_ record: CKRecord) async {
        let recordName = record.recordID.recordName
        let systemFields = RecordCoder.archiveSystemFields(record)
        if let id = recordName.dropPrefixOrNil("item-") {
            // Every item change bumps `updatedAt`. Dates are stored to the
            // millisecond, so compare with that much tolerance.
            let sent = record["updatedAt"] as? Date
            confirming.remove(recordName) // uploaded again while a fetch is running
            try? await database.write { db in
                guard var item = try ItemRecord.fetchOne(db, key: id) else {
                    // Deleted while its upload was in flight: that version was seen too.
                    guard var deleted = try AppDatabase.deletedVersion(db, recordName) else { return }
                    deleted.systemFields = systemFields
                    return try AppDatabase.setDeletedVersion(db, deleted, recordName)
                }
                try Self.setUnconfirmed(db, upload: recordName, true)
                item.ckSystemFields = systemFields
                if sent.map({ abs(item.updatedAt.timeIntervalSince($0)) < 0.001 }) ?? true {
                    item.syncState = "synced"
                }
                try item.update(db)
            }
        } else if let id = recordName.dropPrefixOrNil("vault-") {
            let sent = record["encAttributes"] as? Data
            try? await database.write { db in
                guard var vault = try VaultRecord.fetchOne(db, key: id) else { return }
                vault.ckSystemFields = systemFields
                if sent == nil || vault.encAttributes == sent { vault.syncState = "synced" }
                try vault.update(db)
            }
        } else if let id = recordName.dropPrefixOrNil("attach-") {
            confirming.remove(recordName)
            try? await database.write { db in
                try db.execute(sql: "UPDATE attachment SET syncState = 'synced' WHERE id = ? AND syncState = 'pending'", arguments: [id])
                if db.changesCount > 0 { try Self.setUnconfirmed(db, upload: recordName, true) }
            }
        }
        await requeueIfPending(record.recordID)
    }

    /// The table and row ID behind a vault or item record, the two that carry an etag.
    private static func etagRow(_ recordName: String) -> (table: String, id: String)? {
        if let id = recordName.dropPrefixOrNil("item-") { return ("item", id) }
        if let id = recordName.dropPrefixOrNil("vault-") { return ("vault", id) }
        return nil
    }

    private func requeueIfPending(_ recordID: CKRecord.ID) async {
        guard let (table, id) = Self.etagRow(recordID.recordName) else { return }
        let state = try? await database.writer.read { db in
            try String.fetchOne(db, sql: "SELECT syncState FROM \(table) WHERE id = ?", arguments: [id])
        }
        if state == "pending" {
            engine?.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        }
    }

    /// The server no longer has this record, so its etag would fail every save.
    func forgetEtag(_ recordID: CKRecord.ID) async {
        if recordID.recordName == "account" {
            try? await database.removeSyncMetaValues(keys: [Self.accountSystemFieldsKey])
        }
        guard let (table, id) = Self.etagRow(recordID.recordName) else { return }
        try? await database.write { db in
            try db.execute(sql: "UPDATE \(table) SET ckSystemFields = NULL WHERE id = ?", arguments: [id])
        }
    }

    /// Uploads a row whose record is gone from the server as a new one, if the row is
    /// still here.
    func recreate(_ recordID: CKRecord.ID) async {
        await forgetEtag(recordID)
        await requeueIfPending(recordID)
    }

    func noteUploadProblem(_ error: CKError) {
        // CKSyncEngine tries these again by itself.
        let passing: [CKError.Code] = [
            .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited, .notAuthenticated, .operationCancelled]
        if passing.contains(error.code) { return }
        uploadProblem = error.code == .quotaExceeded ? "iCloud storage is full" : error.localizedDescription
    }

    /// iCloud has a version of this vault, item or file that wasn't seen here before a save.
    func resolveConflict(with serverRecord: CKRecord) async {
        // That can be our own upload, if the app quit before it heard of it. No fetch
        // brought this version, so it isn't confirmed either.
        if ["Item", "Attachment"].contains(serverRecord.recordType) {
            confirming.remove(serverRecord.recordID.recordName)
            try? await database.write { try Self.setUnconfirmed($0, upload: serverRecord.recordID.recordName, true) }
        }
        // Re-apply LWW against the server copy, then retry on top of it.
        await applyRemoteRecord(serverRecord)
        guard let (table, id) = Self.etagRow(serverRecord.recordID.recordName) else { return }
        // One that is newer but can't be stored yet, such as a move to a vault that isn't
        // here, wins once it can. Ours stays pending until then.
        if (deferredRecords + failedRecords).contains(where: { $0.recordID == serverRecord.recordID }),
           let changed = serverRecord["updatedAt"] as? Date,
           let ours = try? await database.writer.read({ try Date.fetchOne($0, sql: "SELECT updatedAt FROM \(table) WHERE id = ?", arguments: [id]) }),
           ours <= changed { return }
        // Retry only if the local version won, on top of the server's etag
        // (even if its copy couldn't be applied, or we'd conflict forever).
        let systemFields = RecordCoder.archiveSystemFields(serverRecord)
        try? await database.write { db in
            try db.execute(
                sql: "UPDATE \(table) SET ckSystemFields = ? WHERE id = ? AND syncState = 'pending'",
                arguments: [systemFields, id]
            )
        }
        await requeueIfPending(serverRecord.recordID)
    }

    func handleSaveFailure(_ failure: CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave, syncEngine: CKSyncEngine) async {
        Self.log.error("save failed [\(failure.record.recordType, privacy: .public) \(failure.record.recordID.recordName, privacy: .public)] code=\(failure.error.code.rawValue): \(String(describing: failure.error), privacy: .public)")
        switch failure.error.code {
        case .serverRecordChanged:
            guard let serverRecord = failure.error.serverRecord else { return }
            // An account save either re-queued itself above, was superseded by the
            // server's copy, or halted sync. Never retry it blindly.
            // An attachment never changes, so the server's copy is the same file.
            if failure.record.recordType == "Account" { return await applyRemoteRecord(serverRecord) }
            await resolveConflict(with: serverRecord)
            if failure.record.recordType == "Attachment" || Self.etagRow(failure.record.recordID.recordName) != nil { return }
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(failure.record.recordID)])

        case .zoneNotFound:
            await forgetEtag(failure.record.recordID)
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(failure.record.recordID)])

        case .unknownItem:
            // Vaults and items: see `.sentRecordZoneChanges`.
            if Self.etagRow(failure.record.recordID.recordName) != nil { return }
            await forgetEtag(failure.record.recordID)
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(failure.record.recordID)])

        default:
            noteUploadProblem(failure.error)
        }
    }
}

extension String {
    func dropPrefixOrNil(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

/// Thrown when an attachment id (from a CloudKit recordName) is not a canonical
/// UUID or would resolve outside the Attachments directory.
private enum AttachmentPathError: Error { case invalidID }
