import Foundation
import GRDB

/// SQLite database. Every sensitive column holds AES-GCM ciphertext; plaintext
/// is limited to IDs, timestamps, and sync bookkeeping.
public enum StorageError: Error {
    /// The App Group container couldn't be resolved — the entitlement is missing
    /// or the identifier is wrong. Surfaced so bootstrap routes to the error
    /// screen instead of silently falling back to an unshared sandbox location.
    case appGroupContainerUnavailable(String)
}

public struct AppDatabase: Sendable {
    public let writer: any DatabaseWriter
    /// Where this vault's attachment ciphertext lives.
    public let attachmentsDirectory: URL
    private var checkChange: @Sendable () throws -> Void = {}

    /// Without `attachmentsDirectory` files go to a private temporary folder, so an
    /// in-memory database can never touch the real vault's.
    public init(writer: any DatabaseWriter, attachmentsDirectory: URL? = nil) throws {
        self.writer = writer
        self.attachmentsDirectory = attachmentsDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("passwards-attachments-\(UUID().uuidString)", isDirectory: true)
        try migrator.migrate(writer)
    }

    /// The on-disk vault directory (…/2Password). Holds the SQLite database, its
    /// WAL/SHM sidecars, and the `Attachments/` ciphertext. (Kept at the legacy
    /// name across the rename so existing data stays reachable.)
    ///
    /// `appGroupIdentifier` nil → the per-app `Application Support` directory
    /// (macOS uses this; behavior is byte-identical to before). Non-nil → the
    /// shared App Group container, so an extension (the iOS AutoFill provider)
    /// can reach the same vault. The iOS app passes the group id from launch.
    public static func vaultDirectory(appGroupIdentifier: String? = nil) throws -> URL {
        let base: URL
        if let appGroupIdentifier {
            guard let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: appGroupIdentifier
            ) else {
                throw StorageError.appGroupContainerUnavailable(appGroupIdentifier)
            }
            base = container
        } else {
            base = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
        }
        return base.appendingPathComponent("2Password", isDirectory: true)
    }

    /// Opens (creating if needed) the on-disk database. See `vaultDirectory` for
    /// where it lives; `appGroupIdentifier` nil keeps the macOS Application Support
    /// location, non-nil uses the shared App Group container (iOS).
    public static func open(appGroupIdentifier: String? = nil) throws -> AppDatabase {
        let dir = try vaultDirectory(appGroupIdentifier: appGroupIdentifier)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")
        }
        let pool = try DatabasePool(path: dir.appendingPathComponent("2password.sqlite").path, configuration: config)
        return try AppDatabase(writer: pool, attachmentsDirectory: attachmentsDirectory())
    }

    /// Always in the app's own Application Support, also where the database is in the
    /// shared App Group container.
    private static func attachmentsDirectory() throws -> URL {
        try vaultDirectory().appendingPathComponent("Attachments", isDirectory: true)
    }

    /// Permanently deletes the ENTIRE on-disk vault — database, WAL/SHM sidecars,
    /// and all attachment ciphertext. Used only by the explicit, gated "erase and
    /// start over" recovery path on the database-error screen. Irreversible.
    /// Callers MUST release any open `AppDatabase` first so the file handles are
    /// closed before the directory is removed.
    public static func destroyOnDiskVault(appGroupIdentifier: String? = nil) throws {
        for dir in [try vaultDirectory(appGroupIdentifier: appGroupIdentifier), try attachmentsDirectory()]
        where FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// In-memory database for tests.
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(writer: DatabaseQueue())
    }

    private var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "account") { t in
                t.column("id", .text).primaryKey()
                t.column("email", .text).notNull()
                t.column("kdfSalt", .blob).notNull()
                t.column("kdfIterations", .integer).notNull()
                t.column("encMasterKey", .blob).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "vault") { t in
                t.column("id", .text).primaryKey()
                t.column("encVaultKey", .blob).notNull()
                t.column("encAttributes", .blob).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("syncState", .text).notNull().defaults(to: "pending")
            }
            try db.create(table: "item") { t in
                t.column("id", .text).primaryKey()
                t.column("vaultId", .text).notNull().indexed()
                    .references("vault", onDelete: .cascade)
                t.column("encItemKey", .blob).notNull()
                t.column("encOverview", .blob).notNull()
                t.column("encDetails", .blob).notNull()
                t.column("contentVersion", .integer).notNull().defaults(to: 1)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("trashedAt", .datetime)
                t.column("syncState", .text).notNull().defaults(to: "pending")
                t.column("ckSystemFields", .blob)
            }
            try db.create(table: "itemVersion") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("itemId", .text).notNull().indexed()
                    .references("item", onDelete: .cascade)
                t.column("versionNumber", .integer).notNull()
                t.column("encOverview", .blob).notNull()
                t.column("encDetails", .blob).notNull()
                t.column("editedAt", .datetime).notNull()
            }
            try db.create(table: "attachment") { t in
                t.column("id", .text).primaryKey()
                t.column("itemId", .text).notNull().indexed()
                    .references("item", onDelete: .cascade)
                t.column("encMetadata", .blob).notNull()
                t.column("fileSize", .integer).notNull()
                t.column("syncState", .text).notNull().defaults(to: "pending")
            }
            try db.create(table: "syncMeta") { t in
                t.column("key", .text).primaryKey()
                t.column("value", .blob).notNull()
            }
        }
        migrator.registerMigration("v2-tombstones") { db in
            // Deletion tombstones so sync can propagate removals.
            try db.create(table: "tombstone") { t in
                t.column("recordName", .text).primaryKey()
                t.column("deletedAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v3-account-backup") { db in
            // Snapshots of the account's key material taken before an incoming
            // (unauthenticated) CloudKit Account record overwrites it, so a
            // rolled-back or hostile record can't permanently lock the user out.
            try db.create(table: "accountKeyBackup") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountId", .text).notNull()
                t.column("email", .text).notNull()
                t.column("kdfSalt", .blob).notNull()
                t.column("kdfIterations", .integer).notNull()
                t.column("encMasterKey", .blob).notNull()
                t.column("replacedAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v4-recovery-code") { db in
            // Opt-in recovery code (forgotten-password recovery). All nullable /
            // defaulted so existing rows and older synced records stay valid.
            try db.alter(table: "account") { t in
                t.add(column: "recoveryEnabled", .boolean).notNull().defaults(to: false)
                t.add(column: "recoveryBlob", .blob)      // master key + Secret Key sealed under the code
                t.add(column: "encRecoveryCode", .blob)   // the code sealed under the master key
            }
        }
        migrator.registerMigration("v5-vault-sync") { db in
            // Lets a vault rename update the server's record and win over an older
            // copy, like items. NULL for vaults last changed before this version.
            try db.alter(table: "vault") { t in
                t.add(column: "updatedAt", .datetime)
                t.add(column: "ckSystemFields", .blob)
            }
        }
        migrator.registerMigration("v6-purge") { db in
            // For items removed after their 30 days in the trash: which version that was.
            try db.alter(table: "tombstone") { t in
                t.add(column: "purgedItem", .text)
                t.add(column: "purgedVersion", .datetime)
            }
        }
        return migrator
    }

    // MARK: Changes by someone who can be stopped

    /// The same database for someone who may only change it while `check` doesn't throw.
    func changeable(while check: @escaping @Sendable () throws -> Void) -> AppDatabase {
        var copy = self
        copy.checkChange = { [checkChange] in
            try check()
            try checkChange()
        }
        return copy
    }

    /// Asks `checkChange` inside the transaction. There is one transaction at a time, so
    /// everything written by someone who is stopped is written before anything that begins
    /// after the stop.
    func write<T: Sendable>(_ change: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try await writer.write { [checkChange] db in
            try checkChange()
            return try change(db)
        }
    }

    // MARK: Sync metadata helpers

    public func syncMetaValue(key: String) async throws -> Data? {
        try await writer.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM syncMeta WHERE key = ?", arguments: [key])
        }
    }

    public func setSyncMetaValue(_ value: Data, key: String) async throws {
        try await write { try Self.setSyncMetaValue($0, value, key: key) }
    }

    static func setSyncMetaValue(_ db: Database, _ value: Data, key: String) throws {
        try db.execute(
            sql: "INSERT INTO syncMeta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            arguments: [key, value]
        )
    }

    /// Set while the account row holds a change made on THIS device (new password,
    /// recovery code on/off) that CloudKit hasn't confirmed yet. Sync must not
    /// replace the row with the server's older copy while it is set.
    static let accountLocallyChangedKey = "accountLocallyChanged"

    static func markAccountLocallyChanged(_ db: Database) throws {
        try setSyncMetaValue(db, Data([1]), key: accountLocallyChangedKey)
    }

    /// Set by the transaction that restores a backup: Touch ID still holds the key of the
    /// replaced vault. Kept until it is off, so that a crash in between can't leave a
    /// Touch ID that opens this vault with the wrong key.
    static let touchIDOutdatedKey = "touchIDOutdated"

    public func isTouchIDOutdated() async throws -> Bool {
        try await syncMetaValue(key: Self.touchIDOutdatedKey) != nil
    }

    public func noteTouchIDReset() async throws {
        try await removeSyncMetaValues(keys: [Self.touchIDOutdatedKey])
    }

    public func hasUnsentChanges() async throws -> Bool {
        try await writer.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM vault WHERE syncState = 'pending')
                    OR EXISTS (SELECT 1 FROM item WHERE syncState = 'pending')
                    OR EXISTS (SELECT 1 FROM attachment WHERE syncState = 'pending')
                    OR EXISTS (SELECT 1 FROM tombstone)
                    OR EXISTS (SELECT 1 FROM syncMeta WHERE key = ?)
                """, arguments: [Self.accountLocallyChangedKey]) ?? true
        }
    }

    func removeSyncMetaValues(keys: [String]) async throws {
        try await write { db in
            for key in keys {
                try db.execute(sql: "DELETE FROM syncMeta WHERE key = ?", arguments: [key])
            }
        }
    }

    // MARK: Account key adoption (with recovery backup)

    public static let maxAccountKeyBackups = 10

    /// Adopts a remote account key record (bootstrap, or a password change that
    /// re-wrapped the master key). Because the record is unauthenticated, the
    /// prior key material is snapshotted into `accountKeyBackup` BEFORE it is
    /// overwritten, so a rolled-back or hostile record can't permanently lock
    /// the user out — their last working KDF params + wrapped master key stay
    /// recoverable on-device. Returns true if the record was adopted.
    @discardableResult
    public func adoptRemoteAccount(_ incoming: AccountCrypto.AccountKeyRecord) async throws -> Bool {
        try await write { db in
            let local = try AccountRecord.fetchOne(db)
            guard local == nil || local?.id == incoming.accountID else { return false }
            if let local, local.encMasterKey != incoming.encMasterKey
                || local.kdfSalt != incoming.kdfSalt
                || local.kdfIterations != incoming.kdfIterations {
                let backup = AccountKeyBackupRecord(
                    id: nil, accountId: local.id, email: local.email,
                    kdfSalt: local.kdfSalt, kdfIterations: local.kdfIterations,
                    encMasterKey: local.encMasterKey, replacedAt: Date())
                try backup.insert(db)
                try db.execute(sql: """
                    DELETE FROM accountKeyBackup WHERE id NOT IN
                    (SELECT id FROM accountKeyBackup ORDER BY replacedAt DESC, id DESC LIMIT ?)
                    """, arguments: [Self.maxAccountKeyBackups])
            }
            let row = AccountRecord(
                id: incoming.accountID, email: incoming.email,
                kdfSalt: incoming.kdfSalt, kdfIterations: incoming.kdfIterations,
                encMasterKey: incoming.encMasterKey,
                createdAt: local?.createdAt ?? Date(),
                recoveryEnabled: incoming.recoveryEnabled,
                recoveryBlob: incoming.recoveryBlob,
                encRecoveryCode: incoming.encRecoveryCode)
            try row.save(db)
            return true
        }
    }

    /// Recovery snapshots of prior account key material, newest first.
    public func accountKeyBackups() async throws -> [AccountKeyBackupRecord] {
        try await writer.read { db in
            try AccountKeyBackupRecord
                .order(sql: "replacedAt DESC, id DESC")
                .fetchAll(db)
        }
    }
}

// MARK: - Records

public struct AccountRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "account"
    public var id: String
    public var email: String
    public var kdfSalt: Data
    public var kdfIterations: Int
    public var encMasterKey: Data
    public var createdAt: Date
    /// Opt-in recovery code (forgotten-password recovery). Optional/defaulted so
    /// rows written before the v4 migration and older synced records decode.
    public var recoveryEnabled: Bool = false
    public var recoveryBlob: Data?
    public var encRecoveryCode: Data?

    public var keyRecord: AccountCrypto.AccountKeyRecord {
        .init(
            accountID: id, email: email, kdfSalt: kdfSalt, kdfIterations: kdfIterations,
            encMasterKey: encMasterKey, recoveryEnabled: recoveryEnabled,
            recoveryBlob: recoveryBlob, encRecoveryCode: encRecoveryCode
        )
    }
}

/// A recovery snapshot of the account's key material, captured before an
/// incoming remote Account record overwrote it.
public struct AccountKeyBackupRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "accountKeyBackup"
    public var id: Int64?
    public var accountId: String
    public var email: String
    public var kdfSalt: Data
    public var kdfIterations: Int
    public var encMasterKey: Data
    public var replacedAt: Date

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct VaultRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "vault"
    public static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy { StoredDate.reading(column: column) }
    public var id: String
    public var encVaultKey: Data
    public var encAttributes: Data
    public var createdAt: Date
    public var syncState: String
    /// When the attributes last changed. Optional: older rows, backups and synced
    /// records don't have it, and count as the oldest.
    public var updatedAt: Date?
    public var ckSystemFields: Data?
}

public struct ItemRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "item"
    public static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy { StoredDate.reading(column: column) }
    public var id: String
    public var vaultId: String
    public var encItemKey: Data
    public var encOverview: Data
    public var encDetails: Data
    public var contentVersion: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var trashedAt: Date?
    public var syncState: String
    public var ckSystemFields: Data?
}

public struct ItemVersionRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "itemVersion"
    public static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy { StoredDate.reading(column: column) }
    public var id: Int64?
    public var itemId: String
    public var versionNumber: Int
    public var encOverview: Data
    public var encDetails: Data
    public var editedAt: Date

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct AttachmentRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "attachment"
    public var id: String
    public var itemId: String
    public var encMetadata: Data
    public var fileSize: Int
    /// "pending" and "synced" as elsewhere, plus the two below.
    public var syncState: String

    /// Stored, but no saved item refers to it yet. Not uploaded; saving the item
    /// makes it pending, and an abandoned one is removed at a later launch.
    static let added = "added"
    /// The item no longer uses it, and iCloud doesn't keep it. The file stays here
    /// while an older version of the item or an unsaved edit can still bring it back.
    static let dropped = "dropped"
}
