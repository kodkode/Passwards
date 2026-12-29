import CryptoKit
import Foundation
import Observation
import PasswardsCore
import Synchronization

public enum AppPhase: Equatable {
    case loading
    case onboarding
    case databaseError
    case locked
    case unlocked
}

/// Cross-platform root state machine: onboarding → locked ⇄ unlocked. Owns the
/// database, key store, and repositories; both apps' UI hangs off it.
///
/// Platform behavior is injected so this stays AppKit/UIKit-free:
/// - `autoLock` / `pasteboard` are the platform-service seams.
/// - `onVaultShouldClearSecrets` / `onVaultShouldRefresh` are wired by each app
///   to its vault view-model (the decrypted-overview cache lives there).
/// - `appGroupIdentifier` is nil on macOS (Application Support, byte-identical to
///   before) and the shared group id on iOS (so the AutoFill extension can read
///   the same vault).
///
/// Explicitly `@MainActor` because this package target has no default actor
/// isolation (the app targets set `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`).
@MainActor
@Observable
public final class AccountController {
    public private(set) var phase: AppPhase = .loading
    public internal(set) var account: AccountRecord?

    public let keyStore = KeyStore()
    public internal(set) var database: AppDatabase?
    public private(set) var vaultRepository: VaultRepository?
    public private(set) var itemRepository: ItemRepository?
    public private(set) var attachmentStore: AttachmentStore?

    /// The unsaved edit that survives a lock or quit (encrypted on disk).
    public let editorDrafts = EditorDraftKeeper()

    /// The save path for edited items; nil until the vault is open.
    public var itemSaver: ItemSaver? {
        guard let itemRepository, let vaultRepository else { return nil }
        return ItemSaver(items: itemRepository, vaults: vaultRepository)
    }

    // Private data kept on this device only, sealed and readable while unlocked; nil
    // until the vault is open. They keep nothing in memory, but whoever reads them
    // must drop what it read on lock.

    /// When and how often items were used.
    public var itemUsage: ItemUsageStore? { database.map { ItemUsageStore(database: $0, keyStore: keyStore) } }
    /// Recent searches, the last sidebar place, and similar.
    public var uiState: UIStateStore? { database.map { UIStateStore(database: $0, keyStore: keyStore) } }
    /// Named sets of vaults.
    public var collections: CollectionStore? { database.map { CollectionStore(database: $0, keyStore: keyStore) } }
    /// SSH agent and command-line requests.
    public var activityLog: ActivityLogStore? { database.map { ActivityLogStore(database: $0, keyStore: keyStore) } }

    /// Decrypted attachment previews live here while unlocked; wiped on lock.
    public static let previewTempDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("2pw-previews", isDirectory: true)

    /// Deletes the decrypted previews. Besides locking, each app calls this at
    /// launch and on quit, since a crash or quit while unlocked never locks.
    public static func purgePreviews(in directory: URL = previewTempDirectory) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Goes up on every lock. Windows that outlive a lock (Settings sheets) watch
    /// it to drop revealed or typed secrets.
    public private(set) var lockCount = 0

    /// Why the vault is locked; nil after launch, or when the platform didn't say.
    public private(set) var lockReason: LockReason?

    /// Why the last Touch ID (Face ID) unlock didn't work; nil if it was only
    /// cancelled. Cleared by the next attempt or unlock.
    public private(set) var biometricProblem: BiometricProblem?

    public enum BiometricProblem: Sendable {
        case unavailable         // e.g. the lid is closed
        case notRecognized       // the finger was refused
        case lockedOut           // too many failed attempts
        case fingerprintsChanged // has to be set up again
    }

    /// What Touch ID can do for the lock screen right now.
    public enum TouchIDStatus: Sendable {
        case off
        case ready
        /// It's on, but the account password has to be typed first.
        case passwordDue
        case unavailable
        case lockedOut
    }

    /// Asks the Keychain and the sensor, so read it when something changed rather
    /// than on every redraw.
    public var touchIDStatus: TouchIDStatus {
        guard biometrics.isOn else { return .off }
        if isPasswordDue || !biometrics.isEnrolled { return .passwordDue }
        return switch biometrics.problem {
        case nil: .ready
        case .unavailable: .unavailable
        case .lockedOut: .lockedOut
        }
    }

    /// Settings that another program had changed and that were put back, at an unlock or
    /// while unlocked. Until `dismissRestoredSettings`.
    public private(set) var restoredSettings: [String] = []
    /// For whoever keeps a copy of those settings. At an unlock, called before the vault opens.
    public var onSettingsRestored: (() -> Void)?

    /// Touch ID was on, but couldn't be set up again after the password was due.
    public private(set) var touchIDNotRestored: TouchIDFailure?
    public enum TouchIDFailure: Sendable { case fingerprintsChanged, failed }

    // Separate, so that closing one message can't swallow the other.
    public func dismissRestoredSettings() { restoredSettings = [] }
    public func dismissTouchIDNotice() { touchIDNotRestored = nil }

    /// Runs `operation` and returns its result, or nil if the vault was locked
    /// meanwhile, so a slow reveal can't show a secret after the lock.
    public func whileUnlocked<T>(_ operation: () async throws -> T) async rethrows -> T? {
        guard phase == .unlocked else { return nil }
        let session = lockCount
        let result = try await operation()
        return phase == .unlocked && lockCount == session ? result : nil
    }

    /// Set when the Secret Key is missing from the Keychain (e.g. fresh machine)
    /// and the lock screen must ask for it.
    public private(set) var needsSecretKeyEntry = false

    /// Human-readable detail shown on the `.databaseError` screen when opening the
    /// on-disk vault failed. Cleared on a successful (re)open.
    public private(set) var bootstrapError: String?

    /// While the Touch ID dialog is up. Its window takes the keyboard from ours, and
    /// there must not be a second one.
    public private(set) var biometricPromptInFlight = false
    /// The system biometric dialog re-activates the app when it's dismissed
    /// (Cancel / Use Password…), which would re-fire the activation hook and
    /// re-prompt in an endless loop — trapping the user before they can reach the
    /// password field. So auto-prompt at most ONCE per locked session; a fresh
    /// lock re-arms it, and the manual biometric button is unaffected.
    private var biometricAutoPrompted = false

    public let sync: SyncController
    private let autoLock: any AutoLockService
    private let pasteboard: any PasteboardService
    private let appGroupIdentifier: String?
    private let previewDirectory: URL
    private let remoteAccountLookup: RemoteAccountLookup
    private let biometrics: TouchIDUnlock
    private let secretKeys: SecretKeys
    private let openDatabase: () throws -> AppDatabase
    private let secureSettings: SecureSettings?

    public typealias RemoteAccountLookup = @MainActor () async throws -> AccountCrypto.AccountKeyRecord?

    /// Wired by the app to shed/refresh its decrypted vault view-model. The
    /// overview cache + edit draft live there, not here.
    public var onVaultShouldClearSecrets: (() -> Void)?
    public var onVaultShouldRefresh: (() async -> Void)?

    public init(
        sync: SyncController,
        autoLock: any AutoLockService,
        pasteboard: any PasteboardService,
        appGroupIdentifier: String? = nil,
        previewDirectory: URL = AccountController.previewTempDirectory,
        remoteAccountLookup: @escaping RemoteAccountLookup = { try await SyncController.fetchRemoteAccount() },
        biometrics: TouchIDUnlock = BiometricUnlock.shared,
        secureSettings: SecureSettings? = nil,
        secretKeys: SecretKeys = SecretKeys(),
        openDatabase: (() throws -> AppDatabase)? = nil
    ) {
        self.sync = sync
        self.autoLock = autoLock
        self.pasteboard = pasteboard
        self.appGroupIdentifier = appGroupIdentifier
        self.previewDirectory = previewDirectory
        self.remoteAccountLookup = remoteAccountLookup
        self.biometrics = biometrics
        self.secureSettings = secureSettings
        self.secretKeys = secretKeys
        self.openDatabase = openDatabase ?? { try AppDatabase.open(appGroupIdentifier: appGroupIdentifier) }
        secureSettings?.onRestored = { [weak self] in self?.noteRestored($0) }
        sync.afterSync = { [weak self] in
            self?.removeDroppedAttachments()
            Task { await self?.refreshAccount() }
        }
    }

    /// One-time setup: open the vault and wire auto-lock. The app shell does the
    /// rest of its platform bootstrap (activation observer, helper controllers).
    public func boot() async {
        await openVaultAndRoute()
        autoLock.onShouldLock = { [weak self] in self?.lock(reason: self?.autoLock.lockReason) }
    }

    /// Auto-prompts biometrics when the app activates while locked. Guarded so the
    /// system prompt can't re-enter and so a manual lock (no activation) is silent.
    public func promptBiometricIfAppropriate() {
        pauseTouchIDIfDue()
        if phase == .unlocked, biometrics.isPaused { // the lid may be open now
            Task { if let key = await keyStore.masterKey { resumeTouchID(key, afterPassword: false) } }
        }
        guard phase == .locked, biometricUnlockAllowed,
              !biometricPromptInFlight, !biometricAutoPrompted else { return }
        biometricAutoPrompted = true
        Task { await unlockWithTouchID() }
    }

    /// Opens the on-disk vault and routes to the right phase. A *recoverable* error
    /// (corruption, a locked file, a failed migration, or a present-but-undecodable
    /// account row) routes to `.databaseError` — NEVER to `.onboarding`. Onboarding's
    /// "create account" path would insert a second account row with a fresh master
    /// key and orphan every already-encrypted item, so a transient open failure must
    /// not be allowed to reach it. `.onboarding` is reached only when the database
    /// opened cleanly and genuinely holds no account.
    public func openVaultAndRoute() async {
        do {
            let db = try openDatabase()
            database = db
            vaultRepository = VaultRepository(database: db, keyStore: keyStore)
            itemRepository = ItemRepository(database: db, keyStore: keyStore)
            attachmentStore = try? AttachmentStore(database: db, keyStore: keyStore)
            editorDrafts.attach(DraftStore(database: db, keyStore: keyStore))
            if try await db.isTouchIDOutdated() { await resetTouchID(db) } // the app ended during a restore
            if let existing = try await vaultRepository?.account() {
                account = existing
                needsSecretKeyEntry = secretKeys.load(accountID: existing.id) == nil
                bootstrapError = nil
                biometricAutoPrompted = false
                phase = .locked
                pauseTouchIDWhenDue()
                try? await attachmentStore?.collectGarbage()
                // Sync moves only ciphertext, so it can run while locked.
                await sync.start(database: db)
                // Otherwise sync does it, once it knows what other devices restored.
                if sync.status == .disabled { try? await itemRepository?.purgeTrash() }
            } else if try await vaultRepository?.hasItems() == true {
                // Account row missing but items remain — a partially-corrupted
                // vault. Route to the error screen (restore / erase), NEVER to
                // onboarding: a fresh account would mint a new master key and
                // orphan the surviving items (encrypted under the lost key).
                bootstrapError = "Your vault’s items are still here, but its account record is missing. Restore from a backup to recover them, or erase and start over if you have no backup."
                phase = .databaseError
            } else {
                bootstrapError = nil
                phase = .onboarding
            }
        } catch {
            bootstrapError = error.localizedDescription
            phase = .databaseError
        }
    }

    /// Permanently erases the on-disk vault and returns to onboarding. Invoked
    /// ONLY from the gated "erase and start over" control on the database-error
    /// screen, after the user types an explicit confirmation. Irreversible.
    public func eraseVaultAndRestartOnboarding() async {
        phase = .loading
        await sync.stop()
        await editorDrafts.clear()
        editorDrafts.attach(nil)
        // Drop every reference to the open database so its file handles close
        // before the files underneath them are deleted.
        database = nil
        vaultRepository = nil
        itemRepository = nil
        attachmentStore = nil
        account = nil
        bootstrapError = nil
        needsSecretKeyEntry = false
        await keyStore.lock()
        try? AppDatabase.destroyOnDiskVault(appGroupIdentifier: appGroupIdentifier)
        // Re-open a fresh, empty database → onboarding.
        await openVaultAndRoute()
    }

    /// Signs out: removes the vault, the Secret Key and Touch ID from this device and
    /// returns to onboarding. What is in iCloud stays. Changes that haven't been sent
    /// are lost (`hasUnsentChanges`), and coming back takes the password and the
    /// Secret Key, so the UI must confirm both first.
    public func signOut() async {
        guard phase == .unlocked, let accountID = account?.id else { return }
        lock() // sheds every secret held outside the key store
        await waitForKeyRemoval()
        await eraseVaultAndRestartOnboarding()
        // If the files couldn't be removed the vault is still here, and needs its key.
        guard phase == .onboarding else { return }
        biometrics.disable()
        secureSettings?.forget(accountID: accountID)
        secretKeys.delete(accountID: accountID)
        UserDefaults.standard.removeObject(forKey: SettingsKeys.lastPasswordUnlock)
    }

    /// Whether this device has something iCloud doesn't have yet (always true when it
    /// has never synced).
    public func hasUnsentChanges() async -> Bool {
        guard let database else { return false }
        return (try? await database.hasUnsentChanges()) ?? true
    }

    /// Re-attempts opening the vault after a `.databaseError`. The app shell may
    /// follow this with a biometric prompt if it became active.
    public func retryOpeningVault() async {
        phase = .loading
        await openVaultAndRoute()
    }

    // MARK: Onboarding

    public struct OnboardingResult {
        public let secretKey: SecretKey
        public let email: String
    }

    public enum CreateAccountError: Error {
        /// This iCloud account already holds a Passwards account. A second one
        /// can't sync, so the UI should steer the user to signing in instead.
        case accountExistsInICloud
    }

    /// The Passwards account in iCloud, for signing in on a new device. nil when there
    /// is none; throws when iCloud couldn't be asked (see `UnlockMessage.setupFailure`).
    public func findCloudAccount() async throws -> AccountCrypto.AccountKeyRecord? {
        try await remoteAccountLookup()
    }

    /// Whether iCloud already holds a Passwards account. False when iCloud can't be
    /// reached, so an offline Mac can still onboard; `SyncEngine` repeats the check
    /// before it moves any data.
    public func cloudHasAccount() async -> Bool {
        ((try? await remoteAccountLookup()) ?? nil) != nil
    }

    /// Creates the account, default vault, and stores the Secret Key in the
    /// Keychain. Runs key derivation off the main thread. Refuses when iCloud
    /// already holds an account unless `allowingSeparateAccount` is set; the new
    /// account then stays on this device only.
    public func createAccount(email: String, password: String, allowingSeparateAccount: Bool = false) async throws -> OnboardingResult {
        guard let vaultRepository else { throw CryptoError.decryptionFailed }
        // Never overwrite an existing vault. Onboarding should only be reachable on a
        // pristine database, but guard here too: if any account row exists, refuse
        // rather than orphan its master key with a second account. The Secret Key is
        // not generated/written until after this check passes.
        guard try await !vaultRepository.hasAccount() else {
            throw VaultRepositoryError.databaseNotEmpty
        }
        if !allowingSeparateAccount, await cloudHasAccount() {
            throw CreateAccountError.accountExistsInICloud
        }
        let new = try await Task.detached(priority: .userInitiated) {
            try AccountCrypto.createAccount(email: email, password: password)
        }.value
        // The Keychain outlives an erased or removed vault, and Touch ID set up for
        // that one would unlock this one with the wrong key.
        biometrics.disable()
        try secretKeys.save(new.secretKey, accountID: new.record.accountID)
        try await vaultRepository.createInitialAccount(new.record)
        await setMasterKey(new.masterKey, accountID: new.record.accountID)
        try await vaultRepository.createVault(attributes: VaultAttributes(name: "Personal", symbolName: "person.fill", colorToken: "blue"))
        account = try await vaultRepository.account()
        // The password was just typed twice, so Touch ID may be used from here on.
        UserDefaults.standard.set(Date(), forKey: SettingsKeys.lastPasswordUnlock)
        return OnboardingResult(secretKey: new.secretKey, email: email)
    }

    /// Lets auto-lock run while the new Secret Key is still on screen, before
    /// onboarding is finished. The Mac app calls this; on iOS it would lock the
    /// user out of onboarding when they switch apps to save the key.
    public func startAutoLockDuringOnboarding() {
        guard phase == .onboarding, account != nil else { return }
        autoLock.start()
    }

    public func finishOnboarding() {
        guard phase != .locked else { return } // auto-locked meanwhile
        enterUnlocked()
        Task { await sync.start(database: database) }
    }

    /// New-device flow: adopt a remote account record after verifying the
    /// typed credentials can actually unwrap the master key.
    public func signInToExistingAccount(remote: AccountCrypto.AccountKeyRecord, password: String, typedSecretKey: String) async throws {
        guard let secretKey = SecretKey(parsing: typedSecretKey) else { throw UnlockError.invalidSecretKeyFormat }
        let masterKey: SymmetricKeyBox
        do {
            masterKey = try await Task.detached(priority: .userInitiated) {
                SymmetricKeyBox(key: try AccountCrypto.unlock(record: remote, password: password, secretKey: secretKey))
            }.value
        } catch {
            throw UnlockError.wrongCredentials
        }
        biometrics.disable() // may be left from a previous vault, as in `createAccount`
        try secretKeys.save(secretKey, accountID: remote.accountID)
        try await vaultRepository?.saveAccount(remote)
        account = try await vaultRepository?.account()
        await setMasterKey(masterKey.key, accountID: remote.accountID)
        UserDefaults.standard.set(Date(), forKey: SettingsKeys.lastPasswordUnlock)
        enterUnlocked()
        await sync.start(database: database)
    }

    // MARK: Lock / unlock

    func enterUnlocked() {
        phase = .unlocked
        lockReason = nil
        biometricProblem = nil
        autoLock.start()
        removeDroppedAttachments()
    }

    /// Deletes files no item needs any more. That takes reading the items, so it runs
    /// after each unlock and sync; a lock meanwhile just stops it.
    private func removeDroppedAttachments() {
        guard phase == .unlocked, let attachmentStore else { return }
        Task { if (try? await attachmentStore.removeDropped()) == true { sync.kick() } }
    }

    /// The last lock's removal of the keys, which first writes the open draft.
    private var keyRemoval: Task<Void, Never>?

    /// Returns once a lock has dropped the keys from memory.
    public func waitForKeyRemoval() async { await keyRemoval?.value }

    /// Waits for a lock in progress, which would otherwise drop the new key.
    private func setMasterKey(_ key: SymmetricKey, accountID: String) async {
        await waitForKeyRemoval()
        let settingsSigned = await settingsWereSigned()
        await keyStore.setMasterKey(key)
        startSettingsProtection(key, accountID: accountID, signedBefore: settingsSigned)
    }

    // MARK: Protected settings

    /// Kept with the vault, so that removing the signed copy doesn't pass for a first use.
    private static let settingsSignedKey = "settingsSigned"

    private func settingsWereSigned() async -> Bool {
        guard secureSettings != nil, let database else { return false }
        return ((try? await database.syncMetaValue(key: Self.settingsSignedKey)) ?? nil) != nil
    }

    private func restoreChangedSettings(_ masterKey: SymmetricKey, accountID: String, signedBefore: Bool) {
        guard let changed = secureSettings?.restoreChanged(masterKey: masterKey, accountID: accountID, signedBefore: signedBefore),
              !changed.isEmpty else { return }
        noteRestored(changed)
    }

    private func noteRestored(_ changed: [String]) {
        restoredSettings += changed.filter { !restoredSettings.contains($0) }
        onSettingsRestored?()
    }

    private func startSettingsProtection(_ masterKey: SymmetricKey, accountID: String, signedBefore: Bool) {
        guard let secureSettings else { return }
        restoreChangedSettings(masterKey, accountID: accountID, signedBefore: signedBefore)
        guard secureSettings.begin(masterKey: masterKey, accountID: accountID), !signedBefore, let database else { return }
        Task { try? await database.setSyncMetaValue(Data([1]), key: Self.settingsSignedKey) }
    }

    // MARK: Touch ID while the password is due

    /// Once the password is due, the key that Touch ID opens the vault with is taken
    /// off this Mac until the password has been typed. Not on iOS: the app and its
    /// AutoFill extension share that key but each count their own time.
    func pauseTouchIDIfDue() {
        guard secureSettings != nil, phase == .locked, !biometricPromptInFlight, isPasswordDue else { return }
        biometrics.pause()
    }

    /// Repeats that when the time is up while the vault stays locked.
    @ObservationIgnored private var pauseTimer: Task<Void, Never>?
    private func pauseTouchIDWhenDue() {
        pauseTouchIDIfDue()
        pauseTimer?.cancel()
        guard secureSettings != nil, let last = Self.lastPasswordUnlock, Self.passwordPeriodHours > 0, !isPasswordDue else { return }
        let remaining = Double(Self.passwordPeriodHours) * 3600 - Date().timeIntervalSince(last)
        pauseTimer = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(remaining + 1), clock: .continuous)) != nil else { return }
            self?.pauseTouchIDIfDue()
        }
    }

    /// After a password unlock, and again whenever the app comes to the front. Only the
    /// first says that it failed, or the message would come back with every activation.
    func resumeTouchID(_ masterKey: SymmetricKey, afterPassword: Bool = true) {
        switch biometrics.resume(masterKey: masterKey) {
        case .fingerprintsChanged: touchIDNotRestored = .fingerprintsChanged
        case .failed: if afterPassword { touchIDNotRestored = .failed }
        case .resumed: touchIDNotRestored = nil
        case .notPaused, .later: break
        }
    }

    /// Turns Touch ID on, if the vault is still unlocked. Throws when that fails.
    public func enableTouchID() async throws {
        guard let key = await keyStore.masterKey, phase != .locked else { throw UnlockError.wrongCredentials }
        try biometrics.enroll(masterKey: key)
    }

    /// Takes over a password or recovery code that sync brought from another device.
    func refreshAccount() async {
        guard let stored = try? await vaultRepository?.account(), stored.id == account?.id, stored != account else { return }
        account = stored
    }

    public enum UnlockError: Error {
        case wrongCredentials
        case missingSecretKey
        /// The typed Secret Key isn't a valid key (wrong format/length/prefix) —
        /// distinct from "the credentials didn't unlock", so the UI can guide the
        /// user to re-check the key itself.
        case invalidSecretKeyFormat
    }

    public func unlock(password: String, typedSecretKey: String? = nil) async throws {
        await refreshAccount()
        guard let account else { throw UnlockError.wrongCredentials }
        let secretKey: SecretKey
        if let typed = typedSecretKey, !typed.isEmpty {
            guard let parsed = SecretKey(parsing: typed) else { throw UnlockError.invalidSecretKeyFormat }
            secretKey = parsed
        } else if let stored = secretKeys.load(accountID: account.id) {
            secretKey = stored
        } else {
            needsSecretKeyEntry = true
            throw UnlockError.missingSecretKey
        }

        let record = account.keyRecord
        let masterKey: SymmetricKeyBox
        do {
            masterKey = try await Task.detached(priority: .userInitiated) {
                SymmetricKeyBox(key: try AccountCrypto.unlock(record: record, password: password, secretKey: secretKey))
            }.value
        } catch {
            throw UnlockError.wrongCredentials
        }
        // A restore may have replaced the vault while the key was derived.
        guard self.account?.id == account.id else { throw UnlockError.wrongCredentials }

        // Successful manual unlock with a typed key: persist it again.
        if typedSecretKey != nil {
            try? secretKeys.save(secretKey, accountID: account.id)
            needsSecretKeyEntry = false
        }
        await setMasterKey(masterKey.key, accountID: account.id)
        UserDefaults.standard.set(Date(), forKey: SettingsKeys.lastPasswordUnlock)
        enterUnlocked()
        resumeTouchID(masterKey.key)
    }

    public enum PasswordChangeError: Error {
        case wrongCurrentPassword
        case notUnlocked
    }

    /// Changes the account password: verifies the current one by a full key
    /// derivation, then re-wraps the (unchanged) master key under the new AUK.
    /// Biometric unlock stays valid because the master key itself doesn't change.
    public func changeAccountPassword(current: String, new: String) async throws {
        await refreshAccount()
        guard let account, let vaultRepository else { throw PasswordChangeError.notUnlocked }
        guard let masterKey = await keyStore.masterKey else { throw PasswordChangeError.notUnlocked }
        guard let secretKey = secretKeys.load(accountID: account.id) else {
            throw UnlockError.missingSecretKey
        }
        let record = account.keyRecord
        let masterKeyBox = SymmetricKeyBox(key: masterKey)

        let newRecord = try await Task.detached(priority: .userInitiated) {
            guard (try? AccountCrypto.unlock(record: record, password: current, secretKey: secretKey)) != nil else {
                throw PasswordChangeError.wrongCurrentPassword
            }
            return try AccountCrypto.changePassword(
                record: record,
                masterKey: masterKeyBox.key,
                newPassword: new,
                secretKey: secretKey
            )
        }.value

        try await vaultRepository.savePassword(newRecord)
        self.account = try await vaultRepository.account()
        UserDefaults.standard.set(Date(), forKey: SettingsKeys.lastPasswordUnlock)
        // Push the re-wrapped account record to iCloud (if sync is active).
        sync.kick()
    }

    /// Verifies the account password by a full key derivation. No state change —
    /// used to gate revealing the Secret Key / re-saving the Emergency Kit.
    public func verifyAccountPassword(_ password: String) async -> Bool {
        await refreshAccount()
        guard let account, let secretKey = secretKeys.load(accountID: account.id) else { return false }
        let record = account.keyRecord
        return await Task.detached(priority: .userInitiated) {
            (try? AccountCrypto.unlock(record: record, password: password, secretKey: secretKey)) != nil
        }.value
    }

    // MARK: Recovery code

    public enum RecoveryError: Error {
        case notUnlocked
        case wrongCurrentPassword
        case invalidCode
        case noRecoveryConfigured
        case noAccountFound
    }

    /// True when an opt-in recovery code is currently active for this account.
    public var hasRecoveryCode: Bool { account?.recoveryEnabled == true }

    /// Generates (or rotates) the recovery code. Gated on re-entering the current
    /// password — you can only create a recovery path while you still have access.
    /// Escrows the master key + Secret Key sealed under the new code (synced via
    /// iCloud), and returns the code to display once.
    public func createRecoveryCode(currentPassword: String) async throws -> RecoveryCode {
        let new = try await prepareRecoveryCode(currentPassword: currentPassword)
        try await activateRecoveryCode(new)
        return new.code
    }

    /// A recovery code that isn't active yet. Holds a secret: drop it on lock.
    public struct NewRecoveryCode: Sendable {
        public let code: RecoveryCode
        let recoveryBlob: Data
        let encRecoveryCode: Data
        let accountID: String
        let session: Int
    }

    /// Makes a new code without activating it, so that the user can first prove they
    /// wrote it down. Until `activateRecoveryCode`, an existing code stays valid.
    public func prepareRecoveryCode(currentPassword: String) async throws -> NewRecoveryCode {
        await refreshAccount()
        guard let account else { throw RecoveryError.notUnlocked }
        guard let masterKey = await keyStore.masterKey else { throw RecoveryError.notUnlocked }
        guard let secretKey = secretKeys.load(accountID: account.id) else {
            throw UnlockError.missingSecretKey
        }
        let session = lockCount
        guard await verifyAccountPassword(currentPassword) else { throw RecoveryError.wrongCurrentPassword }
        let accountID = account.id
        let masterKeyBox = SymmetricKeyBox(key: masterKey)
        let result = try await Task.detached(priority: .userInitiated) {
            try AccountCrypto.enableRecovery(masterKey: masterKeyBox.key, secretKey: secretKey, accountID: accountID)
        }.value
        guard lockCount == session else { throw RecoveryError.notUnlocked }
        return NewRecoveryCode(
            code: result.code, recoveryBlob: result.recoveryBlob, encRecoveryCode: result.encRecoveryCode,
            accountID: accountID, session: session)
    }

    /// Makes `new` the valid code, replacing any earlier one.
    public func activateRecoveryCode(_ new: NewRecoveryCode) async throws {
        // Locked meanwhile: the new code is no longer shown, so keep the old one valid.
        guard let vaultRepository, lockCount == new.session, account?.id == new.accountID else {
            throw RecoveryError.notUnlocked
        }
        try await vaultRepository.setRecoveryFields(
            recoveryBlob: new.recoveryBlob, encRecoveryCode: new.encRecoveryCode, accountID: new.accountID
        )
        self.account = try await vaultRepository.account()
        sync.kick()
    }

    /// Decrypts the stored recovery code for re-viewing while unlocked.
    public func revealRecoveryCode() async -> String? {
        await refreshAccount()
        guard let account, account.recoveryEnabled, let enc = account.encRecoveryCode else { return nil }
        guard let masterKey = await keyStore.masterKey else { return nil }
        let accountID = account.id
        let box = SymmetricKeyBox(key: masterKey)
        return await Task.detached(priority: .userInitiated) {
            try? AccountCrypto.revealRecoveryCode(encRecoveryCode: enc, masterKey: box.key, accountID: accountID)
        }.value
    }

    /// Turns off recovery, destroying the escrowed material (locally and, via the
    /// overwrite-with-random scheme, in iCloud) so the old code no longer works.
    /// The local blob is overwritten immediately, so the code is dead on-device at
    /// once. When sync is running we then AWAIT the push so the un-openable account
    /// record reaches iCloud before returning; if sync is off/offline the stale
    /// cloud copy is overwritten on the next sync instead (the account record is
    /// always re-enqueued).
    public func disableRecovery() async throws {
        guard let account, let vaultRepository else { throw RecoveryError.notUnlocked }
        let tombstone = try AccountCrypto.recoveryTombstone()
        try await vaultRepository.disableRecovery(tombstone: tombstone, accountID: account.id)
        self.account = try await vaultRepository.account()
        await sync.pushChangesAndWait()
    }

    /// Regains access with a recovery code when the password is forgotten, then
    /// sets a new password. Works on this device or, on a fresh machine, by
    /// pulling the account record from iCloud. The recovery code stays valid.
    public func recoverWithCode(_ codeString: String, newPassword: String) async throws {
        guard let code = RecoveryCode(parsing: codeString) else { throw RecoveryError.invalidCode }
        guard let vaultRepository else { throw RecoveryError.notUnlocked }
        await refreshAccount()

        let localAccountID = account?.id
        let record: AccountCrypto.AccountKeyRecord
        if let local = account {
            record = local.keyRecord
        } else if let remote = try await remoteAccountLookup() {
            record = remote
        } else {
            throw RecoveryError.noAccountFound
        }
        guard record.recoveryEnabled, let recoveryBlob = record.recoveryBlob else {
            throw RecoveryError.noRecoveryConfigured
        }
        let accountID = record.accountID

        let recovered: (masterKey: SymmetricKeyBox, secretKey: SecretKey)
        do {
            recovered = try await Task.detached(priority: .userInitiated) {
                let r = try AccountCrypto.recover(recoveryBlob: recoveryBlob, code: code, accountID: accountID)
                return (SymmetricKeyBox(key: r.masterKey), r.secretKey)
            }.value
        } catch {
            throw RecoveryError.invalidCode
        }

        // Persist the recovered Secret Key and set the new password (re-wraps the
        // master key under the new AUK; recovery material carries through).
        try secretKeys.save(recovered.secretKey, accountID: accountID)
        let masterBox = recovered.masterKey
        let secretKey = recovered.secretKey
        let newRecord = try await Task.detached(priority: .userInitiated) {
            try AccountCrypto.changePassword(
                record: record, masterKey: masterBox.key, newPassword: newPassword, secretKey: secretKey
            )
        }.value

        if localAccountID == nil {
            try await vaultRepository.saveAccount(newRecord, locallyChanged: true)
        } else {
            try await vaultRepository.savePassword(newRecord)
        }
        if Self.touchIDIsStale(localAccountID: localAccountID, recoveredAccountID: accountID) {
            biometrics.disable()
        }
        self.account = try await vaultRepository.account()
        await setMasterKey(masterBox.key, accountID: accountID)
        needsSecretKeyEntry = false
        UserDefaults.standard.set(Date(), forKey: SettingsKeys.lastPasswordUnlock)
        enterUnlocked()
        resumeTouchID(masterBox.key)
        await sync.start(database: database)
        sync.kick()
    }

    /// Whether Touch ID may still be set up for another vault: it outlives an erased
    /// one, and would unlock this one with the wrong key. An account that was already
    /// on this device keeps its master key through a recovery, so Touch ID stays valid.
    static func touchIDIsStale(localAccountID: String?, recoveredAccountID: String) -> Bool {
        localAccountID != recoveredAccountID
    }

    // MARK: Encrypted backup

    public enum BackupRestoreError: LocalizedError {
        case notUnlocked
        case wrongCredentials
        case keychainUnreadable
        /// The vault here is as it was, but the Keychain has the backup's Secret Key.
        case keychainNotPutBack
        /// The vault here is as it was, but nobody knows what the Keychain has.
        case keychainStateUnknown

        public var errorDescription: String? {
            switch self {
            case .notUnlocked, .wrongCredentials: nil
            case .keychainUnreadable: "The Keychain on this device couldn’t be read. Nothing was changed. Try again."
            case .keychainNotPutBack:
                "The vault on this device wasn’t changed, but the Keychain couldn’t be put back as it was: it now holds this backup’s Secret Key. Try again."
            case .keychainStateUnknown:
                "The vault on this device wasn’t changed, but the Keychain can’t be read right now: it may hold this backup’s Secret Key or what was there before. Try again."
            }
        }
    }

    /// Produces an encrypted `.pwbackup` of the whole vault, sealed under the
    /// current master key. Requires being unlocked.
    /// `includeRecovery: false` produces a password-only backup (the recovery
    /// escrow is stripped from the header), so the exported file can't be opened
    /// with a recovery code — the way to make a backup that disabling/rotating a
    /// code actually covers.
    public func makeBackupData(includeRecovery: Bool = true) async throws -> Data {
        try await makeBackup(includeRecovery: includeRecovery).data
    }

    /// Also returns the titles of the items with an attached file that isn't in the
    /// backup because it couldn't be read here, one per file.
    public func makeBackup(includeRecovery: Bool = true) async throws -> (data: Data, missingFiles: [String]) {
        guard let database, let attachmentStore else { throw BackupRestoreError.notUnlocked }
        guard let masterKey = await keyStore.masterKey else { throw BackupRestoreError.notUnlocked }
        let store = BackupStore(database: database, attachmentsDirectory: attachmentStore.directory)
        let collected = try await store.collect()
        var missing: [String] = []
        for file in collected.missingFiles {
            missing.append((try? await itemRepository?.item(id: file.itemId))?.overview.title ?? "Untitled")
        }
        let box = SymmetricKeyBox(key: masterKey)
        let data = try await Task.detached(priority: .userInitiated) {
            try BackupArchive.encode(
                account: collected.account, contents: collected.contents,
                masterKey: box.key, createdAt: Date(), includeRecovery: includeRecovery
            )
        }.value
        return (data, missing)
    }

    /// Restores a backup using the account password + Secret Key. Replaces the
    /// local vault entirely. Works on a fresh Mac (onboarding) or the current one.
    public func restoreBackup(fileData: Data, password: String, typedSecretKey: String) async throws {
        let session = lockCount
        guard let secretKey = SecretKey(parsing: typedSecretKey) else { throw BackupRestoreError.wrongCredentials }
        // Off the main actor, like the other heavy steps: a backup can hold large files.
        let file = try await Task.detached(priority: .userInitiated) { try BackupArchive.decode(fileData) }.value
        let header = file.account.keyRecord
        let masterBox: SymmetricKeyBox
        do {
            masterBox = try await Task.detached(priority: .userInitiated) {
                SymmetricKeyBox(key: try AccountCrypto.unlock(record: header, password: password, secretKey: secretKey))
            }.value
        } catch {
            throw BackupRestoreError.wrongCredentials
        }
        let contents = try await Task.detached(priority: .userInitiated) {
            try BackupArchive.openContents(file, masterKey: masterBox.key)
        }.value
        try await applyRestore(accountToStore: file.account, contents: contents, masterKey: masterBox.key, secretKey: secretKey, session: session)
    }

    /// Restores a backup using a recovery code, then sets a new password (the
    /// backup's old password is unknown). Replaces the local vault entirely.
    public func restoreBackup(fileData: Data, recoveryCode: String, newPassword: String) async throws {
        let session = lockCount
        guard let code = RecoveryCode(parsing: recoveryCode) else { throw BackupRestoreError.wrongCredentials }
        let file = try await Task.detached(priority: .userInitiated) { try BackupArchive.decode(fileData) }.value
        let header = file.account.keyRecord
        guard header.recoveryEnabled, let recoveryBlob = header.recoveryBlob else {
            throw BackupRestoreError.wrongCredentials
        }
        let recovered: (master: SymmetricKeyBox, secret: SecretKey)
        do {
            recovered = try await Task.detached(priority: .userInitiated) {
                let r = try AccountCrypto.recover(recoveryBlob: recoveryBlob, code: code, accountID: header.accountID)
                return (SymmetricKeyBox(key: r.masterKey), r.secretKey)
            }.value
        } catch {
            throw BackupRestoreError.wrongCredentials
        }
        let contents = try await Task.detached(priority: .userInitiated) {
            try BackupArchive.openContents(file, masterKey: recovered.master.key)
        }.value
        // Re-wrap the master key under the new password so normal unlock works after.
        let newKeyRecord = try await Task.detached(priority: .userInitiated) {
            try AccountCrypto.changePassword(
                record: header, masterKey: recovered.master.key,
                newPassword: newPassword, secretKey: recovered.secret
            )
        }.value
        var accountToStore = file.account
        accountToStore.kdfSalt = newKeyRecord.kdfSalt
        accountToStore.encMasterKey = newKeyRecord.encMasterKey
        accountToStore.recoveryEnabled = newKeyRecord.recoveryEnabled
        accountToStore.recoveryBlob = newKeyRecord.recoveryBlob
        accountToStore.encRecoveryCode = newKeyRecord.encRecoveryCode
        try await applyRestore(accountToStore: accountToStore, contents: contents, masterKey: recovered.master.key, secretKey: recovered.secret, session: session, passwordChanged: true)
    }

    private func applyRestore(accountToStore: AccountRecord, contents: BackupContents, masterKey: SymmetricKey, secretKey: SecretKey, session: Int, passwordChanged: Bool = false) async throws {
        guard let database, let attachmentStore else { throw BackupRestoreError.notUnlocked }
        // Before anything is changed: if this can't be read, a failed restore couldn't put
        // it back.
        let entryBefore: Data?
        do { entryBefore = try secretKeys.entry(accountID: accountToStore.id) } catch { throw BackupRestoreError.keychainUnreadable }
        // Tear down any running sync engine first, and AWAIT it so the old engine
        // is fully released before we wipe its state token. `restore` clears the
        // persisted CKSyncEngine token, but a live engine keeps its token in memory
        // and `start()` is a no-op while it's running — so without this stop the
        // trailing `start()` wouldn't re-bootstrap and the device would resume from
        // the pre-restore token. Awaiting guarantees no lingering engine can
        // re-persist the stale token across the destructive restore; the trailing
        // `start()` then recreates the engine for a full fetch+reconcile.
        await sync.stop()
        let store = BackupStore(database: database, attachmentsDirectory: attachmentStore.directory)
        let stored: AccountRecord
        // An account never changes its Secret Key. So if the vault that is here now lacks its
        // own, this is it, whatever becomes of the restore.
        let isOwnKeyMissing = entryBefore == nil && accountToStore.id == account?.id
        let isKeyReplaced = Mutex(false)
        do {
            if isOwnKeyMissing { try secretKeys.save(secretKey, accountID: accountToStore.id) }
            stored = try await store.restore(
                account: accountToStore, contents: contents, masterKey: masterKey, passwordChanged: passwordChanged
            ) { [secretKeys] in
                // Before the commit, because it can fail, and the restored vault can't be
                // opened without it. But last, because what was there might not go back.
                guard !isOwnKeyMissing, entryBefore.flatMap(SecretKeys.key) != secretKey else { return }
                try secretKeys.save(secretKey, accountID: accountToStore.id)
                isKeyReplaced.withLock { $0 = true }
            }
        } catch {
            // The vault is as it was. Only what this restore replaced is undone.
            var error = error
            if isKeyReplaced.withLock({ $0 }) {
                do {
                    if try !secretKeys.reset(to: entryBefore, accountID: accountToStore.id) { error = BackupRestoreError.keychainNotPutBack }
                } catch _ {
                    error = BackupRestoreError.keychainStateUnknown
                }
            }
            await sync.start(database: database)
            throw error
        }
        // The vault has been replaced. From here on nothing may throw: the rest has to follow.
        account = stored
        // Its key may belong to the replaced vault; the user can turn it on again.
        await resetTouchID(database)
        await editorDrafts.clear() // one from the replaced vault, if it was written meanwhile
        needsSecretKeyEntry = false
        if await openRestoredVault(masterKey: masterKey, session: session) {
            startSettingsProtection(masterKey, accountID: accountToStore.id, signedBefore: false)
            UserDefaults.standard.set(Date(), forKey: SettingsKeys.lastPasswordUnlock)
        }
        await sync.start(database: database)
        sync.kick()
    }

    private func resetTouchID(_ database: AppDatabase) async {
        biometrics.disable()
        guard !biometrics.isOn else { return } // tried again at the next launch
        try? await database.noteTouchIDReset()
    }

    /// Unlocks the vault just restored, unless the app locked since the restore
    /// began (`session` is the `lockCount` from then). It then stays locked, and
    /// the user unlocks with the backup's password.
    func openRestoredVault(masterKey: SymmetricKey, session: Int) async -> Bool {
        await waitForKeyRemoval()
        await keyStore.lock() // drops the replaced vault's keys
        await keyStore.setMasterKey(masterKey)
        onVaultShouldClearSecrets?()
        await onVaultShouldRefresh?()
        // Nothing may suspend between this check and `enterUnlocked`.
        guard lockCount == session else {
            lock() // in case the replaced vault was unlocked again meanwhile
            await waitForKeyRemoval()
            await keyStore.lock()
            onVaultShouldClearSecrets?()
            return false
        }
        enterUnlocked()
        return true
    }

    @discardableResult
    public func unlockWithTouchID() async -> Bool {
        guard phase == .locked, biometricUnlockAllowed, !biometricPromptInFlight else { return false }
        biometricPromptInFlight = true
        defer { biometricPromptInFlight = false }
        // Showing the system dialog (whether from the manual biometric button or
        // the auto-prompt) re-activates the app when it's dismissed, which fires
        // the activation hook. Mark the session as prompted up front so that
        // dismissal can't trigger a second auto-prompt (the "Cancel twice" bug).
        biometricAutoPrompted = true
        biometricProblem = nil
        let accountID = account?.id
        let result = await biometrics.unlock()
        switch result {
        case .success(let masterKey):
            // The vault may have been replaced, or opened with the password, meanwhile.
            guard let accountID, account?.id == accountID, phase == .locked else { return phase == .unlocked }
            // The date of the last password unlock may be one of the changed settings.
            restoreChangedSettings(masterKey, accountID: accountID, signedBefore: await settingsWereSigned())
            guard phase == .locked else { return phase == .unlocked }
            if isPasswordDue {
                if secureSettings != nil { biometrics.pause() } // never on iOS, see `pauseTouchIDIfDue`
                return false
            }
            await setMasterKey(masterKey, accountID: accountID)
            enterUnlocked()
            return true
        case .invalidated:
            biometrics.disable()
            biometricProblem = .fingerprintsChanged
        case .notRecognized:
            biometricProblem = .notRecognized
        case .lockedOut:
            biometricProblem = .lockedOut
        case .unavailable:
            biometricProblem = .unavailable
        case .userCancelled:
            break
        }
        return false
    }

    /// Biometric unlock is disabled once "require password after N hours" elapses.
    public var biometricUnlockAllowed: Bool {
        biometrics.isAvailable && biometrics.isEnrolled && !isPasswordDue
    }

    private static var passwordPeriodHours: Int {
        UserDefaults.standard.object(forKey: SettingsKeys.requirePasswordAfterHours) as? Int ?? 72
    }
    private static var lastPasswordUnlock: Date? {
        UserDefaults.standard.object(forKey: SettingsKeys.lastPasswordUnlock) as? Date
    }

    /// Whether the account password has to be typed again before Touch ID works. The
    /// lock screen explains it if Touch ID is set up.
    public var isPasswordDue: Bool {
        Self.isPasswordDue(lastUnlock: Self.lastPasswordUnlock, hours: Self.passwordPeriodHours, now: Date())
    }

    /// `hours` 0 means never. A last unlock in the future counts as due: the clock or
    /// the setting was changed, and would otherwise keep Touch ID valid for good.
    static func isPasswordDue(lastUnlock: Date?, hours: Int, now: Date) -> Bool {
        guard hours > 0 else { return false }
        guard let lastUnlock, lastUnlock <= now else { return true }
        return now.timeIntervalSince(lastUnlock) >= Double(hours) * 3600
    }

    /// `keepingClipboard` is for locking as the app leaves the screen: a password
    /// just copied is about to be pasted elsewhere. The caller clears it later.
    public func lock(keepingClipboard: Bool = false, reason: LockReason? = .manual) {
        // A new account can be locked before onboarding is finished; an empty
        // onboarding screen has nothing to lock.
        let isOnboarding = phase == .onboarding && account != nil
        guard phase == .unlocked || isOnboarding else { return }
        autoLock.stop()
        secureSettings?.end()
        let previous = keyRemoval
        keyRemoval = Task {
            await previous?.value
            await editorDrafts.flush() // needs the key
            await keyStore.lock()
        }
        if isOnboarding { Task { await sync.start(database: database) } } // as at launch
        Self.purgePreviews(in: previewDirectory)
        // Shed every decrypted secret the app holds outside the key store:
        // the in-memory overview cache + any in-progress edit draft, and a
        // password/Secret Key still sitting in the clipboard.
        onVaultShouldClearSecrets?()
        if !keepingClipboard { pasteboard.clearSecret() }
        biometricAutoPrompted = false
        lockReason = reason
        biometricProblem = nil
        phase = .locked
        lockCount += 1
        pauseTouchIDWhenDue()
    }
}
