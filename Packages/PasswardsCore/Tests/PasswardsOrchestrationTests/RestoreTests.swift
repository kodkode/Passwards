import CloudKit
import CryptoKit
import Foundation
import GRDB
import Testing
@testable import PasswardsCore
@testable import PasswardsOrchestration

// Nested, because both change the settings of the test process and must not overlap.
extension TouchIDDueTests {
    /// Restoring a backup, from the typed password or recovery code to the open vault.
    /// Each device is a temporary folder with a Keychain and Touch ID in memory.
    @Suite("Restoring a backup") @MainActor
    struct RestoreTests {
        private struct Backup {
            let account: AccountCrypto.NewAccount
            let code: RecoveryCode
            let data: Data
        }

        /// Signs in with a new account and adds a vault with one item and its file.
        private func setUp(_ device: TestDevice, title: String, password: String) async throws -> (AccountController, AccountCrypto.NewAccount) {
            let account = try AccountCrypto.createAccount(email: "\(title)@example.com", password: password, iterations: 1000)
            let database = try device.openDatabase()
            try await VaultRepository(database: database, keyStore: KeyStore()).createInitialAccount(account.record)
            try SecretKeys(blobs: device.keychain).save(account.secretKey, accountID: account.record.accountID)
            let core = await device.launch()
            try await core.unlock(password: password)
            try await core.vaultRepository?.createVault(attributes: VaultAttributes(name: title))
            try await add(title, to: core)
            return (core, account)
        }

        private func add(_ title: String, to core: AccountController) async throws {
            let vault = try #require(try await core.vaultRepository?.allVaults().first)
            let items = try #require(core.itemRepository), files = try #require(core.attachmentStore)
            var item = VaultItem(vaultID: vault.id, overview: ItemOverview(title: title, category: .login))
            item = try await items.create(item)
            let file = try await files.add(data: Data("file of \(title)".utf8), filename: "\(title).txt", itemID: item.id)
            item.details.sections = [ItemSection(fields: [ItemField(label: "file", kind: .file, value: file)])]
            try await items.update(item)
        }

        /// A backup with a recovery code, and the device it was made on.
        private func backup(password: String = "backup-password") async throws -> (TestDevice, AccountController, Backup) {
            let device = try TestDevice()
            let (core, account) = try await setUp(device, title: "saved", password: password)
            let code = try await core.createRecoveryCode(currentPassword: password)
            return (device, core, Backup(account: account, code: code, data: try await core.makeBackupData()))
        }

        // MARK: A new password (PW-04)

        /// iCloud's account record from before the restore, with the backup's password.
        private func olderRecord(of backup: Backup) throws -> CKRecord {
            let account = try BackupArchive.decode(backup.data).account
            return RecordCoder.record(for: account, recordID: .init(recordName: "account", zoneID: .init(zoneName: SyncEngine.zoneName)))
        }

        @Test("A password chosen during a restore survives a crash right after the vault was replaced")
        func newPasswordSurvivesACrash() async throws {
            let (_, _, backup) = try await backup()
            let device = try TestDevice()
            let core = await device.launch()
            // What is on the disk at the first moment the restored account is there.
            var crashed: TestDevice?
            let watcher = CommitWatcher()
            watcher.didCommit = { db in
                guard crashed == nil, (try? AccountRecord.fetchCount(db)) == 1 else { return }
                crashed = try? device.copy()
            }
            let database = try #require(core.database)
            database.writer.add(transactionObserver: watcher, extent: .databaseLifetime)
            try await core.restoreBackup(fileData: backup.data, recoveryCode: backup.code.formatted, newPassword: "brand-new")

            for survivor in [try #require(crashed), device] {
                let database = try survivor.openDatabase()
                let engine = SyncEngine(database: database, containerIdentifier: "iCloud.test") { nil }
                await engine.applyRemoteRecord(try olderRecord(of: backup))
                let account = try #require(try await database.writer.read { try AccountRecord.fetchOne($0) }).keyRecord
                #expect((try? AccountCrypto.unlock(record: account, password: "brand-new", secretKey: backup.account.secretKey)) != nil)
                #expect(await engine.accountNeedsPush())
            }
        }

        @Test("A restore with the backup's own password takes over a newer one from iCloud")
        func oldPasswordIsNotMarkedAsNew() async throws {
            let (_, _, backup) = try await backup()
            let device = try TestDevice()
            let core = await device.launch()
            try await core.restoreBackup(fileData: backup.data, password: "backup-password", typedSecretKey: backup.account.secretKey.formatted)
            let database = try #require(core.database)
            #expect(try await database.syncMetaValue(key: AppDatabase.accountLocallyChangedKey) == nil)

            var newer = try BackupArchive.decode(backup.data).account
            newer.encMasterKey = try AccountCrypto.changePassword(
                record: newer.keyRecord, masterKey: backup.account.masterKey, newPassword: "changed elsewhere", secretKey: backup.account.secretKey
            ).encMasterKey
            let engine = SyncEngine(database: database, containerIdentifier: "iCloud.test") { nil }
            await engine.applyRemoteRecord(RecordCoder.record(
                for: newer, recordID: .init(recordName: "account", zoneID: .init(zoneName: SyncEngine.zoneName))))
            #expect(try await database.writer.read { try AccountRecord.fetchOne($0) }?.encMasterKey == newer.encMasterKey)
        }
    }
}
