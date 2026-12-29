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

        // MARK: Failures and crashes (PW-03)

        enum Target: CaseIterable { case sameAccount, otherAccount, newDevice }
        enum Credential: CaseIterable { case password, recoveryCode }

        /// A device to restore on, with its vault open.
        private struct Situation {
            let device: TestDevice
            let core: AccountController
            let backup: Backup
            let accountID: String?
            let password: String
            let titles: Set<String>
        }

        private static let token = Data("token".utf8)

        private func situation(_ target: Target) async throws -> Situation {
            let (source, sourceCore, backup) = try await backup()
            let device: TestDevice, core: AccountController, result: Situation
            switch target {
            case .sameAccount:
                (device, core) = (source, sourceCore)
                try await core.changeAccountPassword(current: "backup-password", new: "old-password")
                try await add("later", to: core)
                result = Situation(device: device, core: core, backup: backup, accountID: backup.account.record.accountID,
                                   password: "old-password", titles: ["saved", "later"])
            case .otherAccount:
                device = try TestDevice()
                let account: AccountCrypto.NewAccount
                (core, account) = try await setUp(device, title: "other", password: "old-password")
                result = Situation(device: device, core: core, backup: backup, accountID: account.record.accountID,
                                   password: "old-password", titles: ["other"])
            case .newDevice:
                device = try TestDevice()
                core = await device.launch()
                return Situation(device: device, core: core, backup: backup, accountID: nil, password: "", titles: [])
            }
            try await core.database?.setSyncMetaValue(Self.token, key: SyncEngine.stateKey)
            try await core.enableTouchID()
            return result
        }

        private func restore(_ situation: Situation, with credential: Credential) async throws {
            let backup = situation.backup
            switch credential {
            case .password:
                try await situation.core.restoreBackup(
                    fileData: backup.data, password: "backup-password", typedSecretKey: backup.account.secretKey.formatted)
            case .recoveryCode:
                try await situation.core.restoreBackup(fileData: backup.data, recoveryCode: backup.code.formatted, newPassword: "new-password")
            }
        }

        /// The titles of the items, whose files must all open.
        private func contents(of core: AccountController) async throws -> Set<String> {
            let items = try #require(try await core.itemRepository?.allItems())
            for item in items {
                for id in item.attachmentIDs {
                    let file = try await core.attachmentStore?.decrypt(attachmentID: id)
                    #expect(file == Data("file of \(item.overview.title)".utf8))
                }
                #expect(!item.attachmentIDs.isEmpty)
            }
            return Set(items.map(\.overview.title))
        }

        /// Starts the app on `device`, which must hold either the vault from before or the
        /// restored one, complete and with everything that belongs to it.
        private func expectOneWholeVault(_ situation: Situation, _ credential: Credential, on device: TestDevice, _ moment: String) async throws -> Bool {
            let comment = Comment(rawValue: moment)
            let hadTouchID = device.touchID.isOn
            let core = await device.launch()
            let database = try #require(core.database)
            let token = try await database.syncMetaValue(key: SyncEngine.stateKey)
            let count = try await database.writer.read { try ItemRecord.fetchCount($0) }
            let isRestored = core.account?.id == situation.backup.account.record.accountID && count == 1
            #expect(core.sync.isStarted == (core.account != nil), comment)

            guard isRestored else {
                #expect(core.account?.id == situation.accountID, comment)
                guard situation.accountID != nil else {
                    #expect(core.phase == .onboarding, comment)
                    return false
                }
                #expect(core.phase == .locked && !core.needsSecretKeyEntry, comment)
                #expect(token == Self.token, comment)
                #expect(hadTouchID, comment)
                #expect(await core.unlockWithTouchID(), comment)
                #expect(try await contents(of: core) == situation.titles, comment)
                core.lock()
                await core.waitForKeyRemoval()
                try await core.unlock(password: situation.password)
                #expect(try await contents(of: core) == situation.titles, comment)
                return false
            }
            #expect(core.phase == .locked && !core.needsSecretKeyEntry, comment)
            #expect(token == nil, comment)
            let marker = try await database.syncMetaValue(key: AppDatabase.accountLocallyChangedKey)
            #expect((marker != nil) == (credential == .recoveryCode), comment)
            // Its key may belong to the replaced vault.
            #expect(core.touchIDStatus == .off && !device.hardware.hasKey, comment)
            #expect(await !core.unlockWithTouchID(), comment)
            try await core.unlock(password: credential == .password ? "backup-password" : "new-password")
            #expect(try await contents(of: core) == ["saved"], comment)
            // Once it is off, turning it on again lasts.
            try await core.enableTouchID()
            let next = await device.launch()
            #expect(await next.unlockWithTouchID(), comment)
            #expect(try await contents(of: next) == ["saved"], comment)
            return true
        }

        @Test("A crash at any moment leaves one whole vault", arguments: Target.allCases, Credential.allCases)
        func crashAtAnyMoment(target: Target, credential: Credential) async throws {
            let situation = try await situation(target)
            let device = situation.device
            var copies: [(moment: String, device: TestDevice)] = []
            func copy(_ moment: String) {
                do { copies.append((moment, try device.copy())) } catch { Issue.record(error) }
            }
            // While the files are being written.
            copy("before")
            let files = try BackupArchive.openContents(BackupArchive.decode(situation.backup.data), masterKey: situation.backup.account.masterKey).attachmentFiles
            let half = try #require(copies.last).device
            for (id, data) in files { try data.write(to: half.files.appendingPathComponent(id)) }

            let watcher = CommitWatcher()
            watcher.willCommit = { copy("before commit") }
            watcher.didCommit = { _ in copy("after commit") }
            situation.core.database?.writer.add(transactionObserver: watcher, extent: .databaseLifetime)
            device.keychain.onChange = { copy("Keychain changed") }
            try await restore(situation, with: credential)
            device.keychain.onChange = {}
            #expect(situation.core.phase == .unlocked && situation.core.sync.isStarted)
            #expect(try await contents(of: situation.core) == ["saved"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: device.files.path) == Array(files.keys))
            copy("after")

            var restored: [Bool] = []
            for (index, copy) in copies.enumerated() {
                restored.append(try await expectOneWholeVault(
                    situation, credential, on: copy.device, "\(index + 1) of \(copies.count), \(copy.moment)"))
            }
            // Replaced in one step, and never back.
            #expect(restored.first == false && restored.last == true)
            #expect(restored == restored.sorted { !$0 && $1 })
        }

        enum Stage: CaseIterable { case files, secretKey, database }

        @Test("A restore that fails changes nothing, and works once the problem is gone", arguments: Target.allCases, Stage.allCases)
        func failure(target: Target, stage: Stage) async throws {
            let situation = try await situation(target)
            let (device, core) = (situation.device, situation.core)
            let database = try #require(core.database)
            let file = try #require(try BackupArchive.openContents(
                BackupArchive.decode(situation.backup.data), masterKey: situation.backup.account.masterKey).attachments.first?.id)
            // Not on this device, so a failed restore may not leave it here.
            let blocked = device.files.appendingPathComponent(file)
            try? FileManager.default.removeItem(at: blocked)
            switch stage {
            case .files:
                try FileManager.default.createDirectory(at: blocked.appendingPathComponent("in the way"), withIntermediateDirectories: true)
            case .secretKey:
                device.keychain.items["\(KeychainStore.service)|\(situation.backup.account.record.accountID)"] = nil
                device.keychain.refusesToSave = true
            case .database: // at the very end of the transaction
                try await database.writer.write {
                    try $0.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON attachment BEGIN SELECT RAISE(ABORT, 'full'); END")
                }
            }
            let phase = core.phase
            let keychain = device.keychain.items
            let names = try FileManager.default.contentsOfDirectory(atPath: device.files.path).sorted()

            await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }

            #expect(core.phase == phase && core.account?.id == situation.accountID)
            #expect(core.sync.isStarted)
            #expect(device.keychain.items == keychain)
            #expect(try FileManager.default.contentsOfDirectory(atPath: device.files.path).sorted() == names)
            if target != .newDevice {
                #expect(try await database.syncMetaValue(key: SyncEngine.stateKey) == Self.token)
                #expect(try await core.itemRepository?.allItems().count == situation.titles.count)
                if target == .otherAccount { #expect(try await contents(of: core) == situation.titles) }
            }

            device.keychain.refusesToSave = false
            if stage == .files { try FileManager.default.removeItem(at: blocked) }
            try await database.writer.write { try $0.execute(sql: "DROP TRIGGER IF EXISTS full") }
            try await restore(situation, with: .password)
            #expect(try await expectOneWholeVault(situation, .password, on: device, "second try"))
        }

        @Test("Locking in the middle of a restore ends with the restored vault, locked")
        func lockMeanwhile() async throws {
            let situation = try await situation(.otherAccount)
            let core = situation.core
            situation.device.keychain.onChange = { MainActor.assumeIsolated { core.lock() } }
            try await restore(situation, with: .password)
            situation.device.keychain.onChange = {}
            #expect(core.phase == .locked && core.touchIDStatus == .off && core.sync.isStarted)
            #expect(await !core.keyStore.isUnlocked)
            try await core.unlock(password: "backup-password")
            #expect(try await contents(of: core) == ["saved"])
        }

        /// The key is right for the vault that stays, or was there before.
        @Test("A failed restore never takes a Secret Key away", arguments: [Target.sameAccount, .newDevice])
        func secretKeyStays(target: Target) async throws {
            let situation = try await situation(target)
            let keys = SecretKeys(blobs: situation.device.keychain), id = situation.backup.account.record.accountID
            let another = try SecretKey.generate()
            if target == .sameAccount { keys.delete(accountID: id) } else { try keys.save(another, accountID: id) }
            try await situation.core.database?.writer.write {
                try $0.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON item BEGIN SELECT RAISE(ABORT, 'full'); END")
            }
            await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }
            #expect(keys.load(accountID: id) == (target == .sameAccount ? situation.backup.account.secretKey : another))
        }

        // MARK: A Keychain that can't be read (PW-03C)

        @Test("A Secret Key that can't be read isn't taken for a missing one", arguments: [Target.sameAccount, .newDevice], [
            (TestDevice.Keychain.Reading.refused, false), (.refused, true), (.looksEmpty, true),
        ])
        func unreadableKeychain(target: Target, problem: (reading: TestDevice.Keychain.Reading, refusesToSave: Bool)) async throws {
            let situation = try await situation(target)
            let keychain = situation.device.keychain, core = situation.core
            let entry = "\(KeychainStore.service)|\(situation.backup.account.record.accountID)"
            // On a new device it can be from an account that was here before.
            if target == .newDevice { keychain.items[entry] = Data(situation.backup.account.secretKey.formatted.utf8) }
            let (items, phase, isSyncing) = (keychain.items, core.phase, core.sync.isStarted)
            let files = try FileManager.default.contentsOfDirectory(atPath: situation.device.files.path).sorted()
            (keychain.reading, keychain.refusesToSave) = problem

            let error = await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }

            #expect((error as? AccountController.BackupRestoreError == .keychainUnreadable) == (problem.reading == .refused))
            #expect(keychain.items == items)
            #expect(core.phase == phase && core.account?.id == situation.accountID)
            #expect(core.sync.isStarted || !isSyncing)
            #expect(try FileManager.default.contentsOfDirectory(atPath: situation.device.files.path).sorted() == files)
            #expect(try await core.database?.writer.read { try ItemRecord.fetchCount($0) } == situation.titles.count)
            (keychain.reading, keychain.refusesToSave) = (.works, false)
            try await restore(situation, with: .password)
            #expect(try await expectOneWholeVault(situation, .password, on: situation.device, "second try"))
        }

        @Test("A failed restore puts back an entry that isn't a valid Secret Key as it was")
        func invalidEntry() async throws {
            let situation = try await situation(.newDevice)
            let entry = "\(KeychainStore.service)|\(situation.backup.account.record.accountID)"
            situation.device.keychain.items[entry] = Data("written by a later version".utf8)
            try await situation.core.database?.writer.write {
                try $0.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON item BEGIN SELECT RAISE(ABORT, 'full'); END")
            }
            await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }
            #expect(situation.device.keychain.items[entry] == Data("written by a later version".utf8))
        }

        /// The entry is back, but the Keychain can't be read any more, so nobody knows.
        @Test("If the undo can't be checked, the message doesn't say what the Keychain holds", arguments: Entry.allCases)
        private func undoNotChecked(before: Entry) async throws {
            let situation = try await situation(.otherAccount)
            let keychain = situation.device.keychain
            let entry = "\(KeychainStore.service)|\(situation.backup.account.record.accountID)"
            let data = try before.data()
            keychain.items[entry] = data
            keychain.onChange = { [unowned keychain] in if keychain.items[entry] == data { keychain.reading = .refused } }
            situation.core.database?.writer.add(transactionObserver: CommitRefusal(), extent: .databaseLifetime)
            let error = await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }
            #expect(keychain.items[entry] == data)
            #expect(error as? AccountController.BackupRestoreError == .keychainStateUnknown)
            #expect(error?.localizedDescription.contains("it now holds") == false)
        }

        @Test("A Secret Key that is already here isn't written again")
        func keyAlreadyHere() async throws {
            let situation = try await situation(.sameAccount)
            situation.device.keychain.refusesToSave = true
            try await restore(situation, with: .password)
            #expect(try await contents(of: situation.core) == ["saved"])
        }

        private enum Entry: CaseIterable { case none, invalid, otherKey
            func data() throws -> Data? {
                switch self {
                case .none: nil
                case .invalid: Data("written by a later version".utf8)
                case .otherKey: Data(try SecretKey.generate().formatted.utf8)
                }
            }
        }

        /// From its first change on, the Keychain takes no other.
        @Test("Until everything else is in place, a restore doesn't touch the Keychain", arguments: Entry.allCases)
        private func keychainComesLast(before: Entry) async throws {
            let situation = try await situation(.newDevice)
            let keychain = situation.device.keychain
            let entry = "\(KeychainStore.service)|\(situation.backup.account.record.accountID)"
            keychain.items[entry] = try before.data()
            let items = keychain.items
            keychain.onChange = { [unowned keychain] in (keychain.refusesToSave, keychain.refusesToDelete) = (true, true) }
            try await situation.core.database?.writer.write {
                try $0.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON attachment BEGIN SELECT RAISE(ABORT, 'full'); END")
            }
            await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }
            #expect(keychain.items == items)
        }

        @Test("If the commit fails, the Keychain is put back, or the user is told that it isn't",
              arguments: Entry.allCases, [false, true])
        private func commitRefusedAfterKey(before: Entry, isRefused: Bool) async throws {
            let situation = try await situation(.otherAccount)
            let keychain = situation.device.keychain, id = situation.backup.account.record.accountID
            let entry = "\(KeychainStore.service)|\(id)"
            keychain.items[entry] = try before.data()
            let items = keychain.items
            if isRefused {
                keychain.onChange = { [unowned keychain] in (keychain.refusesToSave, keychain.refusesToDelete) = (true, true) }
            }
            let refusal = CommitRefusal()
            situation.core.database?.writer.add(transactionObserver: refusal, extent: .databaseLifetime)
            let error = await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }
            #expect((error as? AccountController.BackupRestoreError == .keychainNotPutBack) == isRefused)
            #expect((keychain.items == items) == !isRefused)
            #expect(situation.core.account?.id == situation.accountID)
            #expect(try await contents(of: situation.core) == situation.titles)

            situation.core.database?.writer.remove(transactionObserver: refusal)
            keychain.onChange = {}
            (keychain.refusesToSave, keychain.refusesToDelete) = (false, false)
            try await restore(situation, with: .password)
            #expect(keychain.items[entry] == Data(situation.backup.account.secretKey.formatted.utf8))
            #expect(try await contents(of: situation.core) == ["saved"])
        }

        @Test("A file that is already here is replaced only together with the vault", arguments: [false, true])
        func differentFile(fails: Bool) async throws {
            let situation = try await situation(.sameAccount)
            let database = try #require(situation.core.database)
            let contents = try BackupArchive.openContents(BackupArchive.decode(situation.backup.data), masterKey: situation.backup.account.masterKey)
            let id = try #require(contents.attachments.first?.id)
            let url = situation.device.files.appendingPathComponent(id)
            try Data("another version".utf8).write(to: url)
            if fails {
                try await database.writer.write {
                    try $0.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON item BEGIN SELECT RAISE(ABORT, 'full'); END")
                }
                await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }
                #expect(try Data(contentsOf: url) == Data("another version".utf8))
            } else {
                try await restore(situation, with: .password)
                #expect(try Data(contentsOf: url) == contents.attachmentFiles[id])
            }
        }

        // MARK: Damaged files (PW-03A)

        /// The same account, and the file of the item in the backup.
        private func situationWithFile() async throws -> (Situation, url: URL, inBackup: Data) {
            let situation = try await situation(.sameAccount)
            let contents = try BackupArchive.openContents(BackupArchive.decode(situation.backup.data), masterKey: situation.backup.account.masterKey)
            let id = try #require(contents.attachments.first?.id)
            return (situation, situation.device.files.appendingPathComponent(id), try #require(contents.attachmentFiles[id]))
        }

        @Test("A damaged file is replaced by the backup's, or the restore fails", arguments: [false, true])
        func damagedFile(isRefused: Bool) async throws {
            let (situation, url, inBackup) = try await situationWithFile()
            let folder = situation.device.files.path
            try Data("damaged".utf8).write(to: url)
            if isRefused { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder) }
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
            if isRefused {
                await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }
                #expect(try await situation.core.itemRepository?.allItems().count == situation.titles.count)
                #expect(try await situation.core.database?.syncMetaValue(key: SyncEngine.stateKey) == Self.token)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
            }
            try await restore(situation, with: .password)
            #expect(try Data(contentsOf: url) == inBackup)
            #expect(try await contents(of: situation.core) == ["saved"])
        }

        /// What a crash leaves before, during and after the moment the vault is replaced.
        private func crashes(_ situation: Situation) async throws -> [(moment: String, device: TestDevice)] {
            var copies: [(moment: String, device: TestDevice)] = []
            func copy(_ moment: String) {
                do { copies.append((moment, try situation.device.copy())) } catch { Issue.record(error) }
            }
            let watcher = CommitWatcher()
            watcher.willCommit = { copy("before commit") }
            watcher.didCommit = { _ in copy("after commit") }
            situation.core.database?.writer.add(transactionObserver: watcher, extent: .databaseLifetime)
            try await restore(situation, with: .password)
            return copies
        }

        @Test("A crash never leaves a damaged file with the restored vault")
        func damagedFileAndCrash() async throws {
            let (situation, url, _) = try await situationWithFile()
            try Data("damaged".utf8).write(to: url)
            var restored = 0
            for copy in try await crashes(situation) {
                let core = await copy.device.launch()
                guard try await core.database?.writer.read({ try ItemRecord.fetchCount($0) }) == 1 else { continue }
                restored += 1
                try await core.unlock(password: "backup-password")
                #expect(try await contents(of: core) == ["saved"], Comment(rawValue: copy.moment))
            }
            #expect(restored > 0)
        }

        private enum Mode { static let unreadable = 0, normal = 0o600 }
        private func set(_ mode: Int, _ url: URL) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }

        /// As a full disk can do, after everything has been written.
        private final class CommitRefusal: TransactionObserver, @unchecked Sendable {
            struct Refused: Error {}
            func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
            func databaseDidChange(with event: DatabaseEvent) {}
            func databaseWillCommit() throws { throw Refused() }
            func databaseDidCommit(_ db: Database) {}
            func databaseDidRollback(_ db: Database) {}
        }

        @Test("If the commit fails, the files are as they were, also one that can't be read", arguments: [false, true], [false, true])
        func commitRefused(isUnreadable: Bool, isDamaged: Bool) async throws {
            let (situation, url, inBackup) = try await situationWithFile()
            let bytes = isDamaged ? Data("damaged".utf8) : inBackup
            try bytes.write(to: url)
            if isUnreadable { try set(Mode.unreadable, url) }
            defer { try? set(Mode.normal, url) }
            let names = try FileManager.default.contentsOfDirectory(atPath: situation.device.files.path).sorted()
            let refusal = CommitRefusal()
            situation.core.database?.writer.add(transactionObserver: refusal, extent: .databaseLifetime)
            await #expect(throws: (any Error).self) { try await restore(situation, with: .password) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: situation.device.files.path).sorted() == names)
            #expect(FileManager.default.isReadableFile(atPath: url.path) != isUnreadable)
            try set(Mode.normal, url)
            #expect(try Data(contentsOf: url) == bytes)

            situation.core.database?.writer.remove(transactionObserver: refusal)
            if isUnreadable { try set(Mode.unreadable, url) }
            try await restore(situation, with: .password)
            #expect(try await contents(of: situation.core) == ["saved"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: situation.device.files.path) == [url.lastPathComponent])
        }

        @Test("A damaged file in the backup doesn't replace one that can't be read now")
        func damagedFileInBackupAndUnreadable() async throws {
            let (situation, url, inBackup) = try await situationWithFile()
            try Data("damaged".utf8).write(to: url)
            let damaged = try await situation.core.makeBackupData()
            try inBackup.write(to: url)
            try set(Mode.unreadable, url)
            defer { try? set(Mode.normal, url) }
            try await situation.core.restoreBackup(
                fileData: damaged, password: "old-password", typedSecretKey: situation.backup.account.secretKey.formatted)
            try set(Mode.normal, url)
            #expect(try await contents(of: situation.core) == ["saved", "later"])
        }

        /// Files are written before their rows, so for a moment a new one has none.
        @Test("Cleaning up after a restore leaves a file that is just being added", arguments: [Target.sameAccount, .otherAccount])
        func fileAddedMeanwhile(target: Target) async throws {
            let situation = try await situation(target)
            let backup = try BackupArchive.openContents(BackupArchive.decode(situation.backup.data), masterKey: situation.backup.account.masterKey)
            let item = try #require(backup.items.first), files = situation.device.files
            let old = try FileManager.default.contentsOfDirectory(atPath: files.path)
            var added: AttachmentRecord?
            let watcher = CommitWatcher()
            watcher.didCommit = { db in
                guard added == nil, (try? AccountRecord.fetchOne(db)?.id) == situation.backup.account.record.accountID else { return }
                added = try? AttachmentStore.write(
                    Data("new".utf8), filename: "new", id: UUID().uuidString, itemID: item.id, key: SymmetricKey(size: .bits256),
                    syncState: AttachmentRecord.added, directory: files)
            }
            situation.core.database?.writer.add(transactionObserver: watcher, extent: .databaseLifetime)
            try await restore(situation, with: .password)
            let row = try #require(added)
            try await situation.core.database?.writer.write { try row.insert($0) }
            let kept = Set(backup.attachments.map(\.id)).union([row.id])
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: files.path)) == kept)
            #expect(!kept.isSuperset(of: old)) // those of the replaced vault are gone
        }

        /// The other way round: the only good copy is the one that is here.
        @Test("A damaged file in the backup doesn't replace a good one")
        func damagedFileInBackup() async throws {
            let (situation, url, inBackup) = try await situationWithFile()
            try Data("damaged".utf8).write(to: url)
            let damaged = Backup(account: situation.backup.account, code: situation.backup.code, data: try await situation.core.makeBackupData())
            try inBackup.write(to: url)
            let core = situation.core
            try await core.restoreBackup(
                fileData: damaged.data, password: "old-password", typedSecretKey: damaged.account.secretKey.formatted)
            #expect(try Data(contentsOf: url) == inBackup)
            #expect(try await contents(of: core) == ["saved", "later"])
        }
    }
}
