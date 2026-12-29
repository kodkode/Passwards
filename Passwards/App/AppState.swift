import SwiftUI
import AppKit
import PasswardsCore
import PasswardsOrchestration

/// macOS app shell around the shared `AccountController` (PasswardsOrchestration).
/// Owns the macOS-only helpers — auto-lock monitor, browser bridge, SSH agent,
/// CLI control, and the `didBecomeActive` biometric observer — and forwards the
/// account/vault lifecycle to `core` so the views keep calling `appState.unlock(…)`
/// etc. unchanged. The iOS app reuses `AccountController` directly with its own shell.
@Observable
final class AppState {
    let core: AccountController

    // Re-expose the lifecycle's nested types so existing call sites keep working
    // (e.g. `AppState.UnlockError`, `AppState.OnboardingResult`).
    typealias OnboardingResult = AccountController.OnboardingResult
    typealias UnlockError = AccountController.UnlockError
    typealias PasswordChangeError = AccountController.PasswordChangeError
    typealias RecoveryError = AccountController.RecoveryError
    typealias BackupRestoreError = AccountController.BackupRestoreError

    let autoLock: AutoLockMonitor
    private(set) var browserBridge: BrowserBridgeController?
    private(set) var sshAgent: SSHAgentController?
    private(set) var cliControl: CLIControlController?

    /// Shared by the main window and Quick Access. Created at bootstrap;
    /// holds no decrypted data until `load()` runs after unlock.
    private(set) var vaultStore: VaultStore?

    /// Decrypted attachment previews live here while unlocked; wiped on lock.
    static let previewTempDirectory = AccountController.previewTempDirectory

    /// The vault was just opened for the first time on this Mac, and Touch ID could be
    /// turned on. The main window asks.
    var offersTouchID = false
    /// For the screen that comes back when erasing a broken vault didn't work.
    var resetFailed = false
    @ObservationIgnored private var lastPhase = AppPhase.loading
    @ObservationIgnored private var isSettingUp = false

    /// The account just made, until its Secret Key has been saved. Here rather than in
    /// the setup screen, so that closing the window doesn't lose it.
    private(set) var newAccount: OnboardingResult?

    init() {
        AutoLockMonitor.splitScreenLockSetting()
        let monitor = AutoLockMonitor()
        self.autoLock = monitor
        var lookup: AccountController.RemoteAccountLookup = { try await SyncController.fetchRemoteAccount() }
        #if DEBUG
        if TestMode.isOn { lookup = TestDriver.cloudAccount }
        #endif
        self.core = AccountController(
            sync: SyncController(),
            autoLock: monitor,
            pasteboard: MacPasteboardService(),
            remoteAccountLookup: lookup,
            secureSettings: SecureSettings()
        )
        core.onSettingsRestored = { [weak self] in self?.settingsRestored() }
        // The decrypted overview cache + edit draft live in VaultStore, so the
        // controller calls back here to shed/refresh them on lock/restore.
        core.onVaultShouldClearSecrets = { [weak self] in
            self?.vaultStore?.clearSecrets()
            self?.newAccount = nil
            EmergencyKitPDF.cancelPendingSave()
        }
        core.onVaultShouldRefresh = { [weak self] in await self?.vaultStore?.refresh() }
        followPhase()
    }

    /// Loads the vault after every unlock, whether or not a window is open.
    private func followPhase() {
        let phase = withObservationTracking { core.phase } onChange: { [weak self] in
            Task { @MainActor in self?.followPhase() }
        }
        if phase == .onboarding || phase == .databaseError {
            isSettingUp = true
        } else if phase == .locked, lastPhase != .locked, lastPhase != .onboarding {
            isSettingUp = false // an existing vault that opened after all
        }
        lastPhase = phase
        guard phase == .unlocked else { return }
        if isSettingUp {
            isSettingUp = false
            offersTouchID = BiometricUnlock.isAvailable && !BiometricUnlock.isOn
            UserDefaults.standard.set(true, forKey: StartList.settingKey)
        }
        let store = ensureVaultStore()
        if let log = core.activityLog { DeveloperActivityStore.shared.log = log }
        sync.onRemoteChanges = { [weak store] in
            Task { await store?.reloadFromRemote() }
        }
        Task {
            await store.load()
            await store.resumeDraft()
            sync.kick()
        }
    }

    // MARK: Forwarded state (read by views via Observation through `core`)

    var phase: AppPhase { core.phase }
    var account: AccountRecord? { core.account }
    var keyStore: KeyStore { core.keyStore }
    var database: AppDatabase? { core.database }
    var vaultRepository: VaultRepository? { core.vaultRepository }
    var itemRepository: ItemRepository? { core.itemRepository }
    var attachmentStore: AttachmentStore? { core.attachmentStore }
    var needsSecretKeyEntry: Bool { core.needsSecretKeyEntry }
    var bootstrapError: String? { core.bootstrapError }
    var hasRecoveryCode: Bool { core.hasRecoveryCode }
    var biometricUnlockAllowed: Bool { core.biometricUnlockAllowed }
    var sync: SyncController { core.sync }

    /// 1P8 shows the account by name; we have only the email, so use its
    /// local part ("user@example.com" → "user").
    var accountDisplayName: String {
        let email = account?.email ?? ""
        return email.split(separator: "@").first.map(String.init) ?? email
    }

    var syncStatusText: String {
        switch sync.status {
        case .disabled: "Off"
        case .idle: "Up to date"
        case .syncing: "Syncing…"
        case .error(let message): "Error: \(message)"
        case .accountUnavailable: "iCloud account unavailable"
        case .accountConflict: "Off: iCloud has a different Passwards account"
        }
    }

    /// The status in a sentence, for the account menu.
    var syncExplanation: String {
        switch sync.status {
        case .disabled: "Your vault is only on this Mac."
        case .idle: "Every change is saved to iCloud, encrypted."
        case .syncing: "Sending and receiving changes."
        case .error: "Changes are safe on this Mac and will be sent when it works again."
        case .accountUnavailable: "Sign in to iCloud in System Settings to sync."
        case .accountConflict: "Your vault is only on this Mac. To sync it, replace the other account in Settings > Account."
        }
    }

    var syncNeedsAttention: Bool {
        switch sync.status {
        case .error, .accountUnavailable, .accountConflict: true
        case .disabled, .idle, .syncing: false
        }
    }

    func ensureVaultStore() -> VaultStore {
        if let vaultStore { return vaultStore }
        let store = VaultStore(appState: self)
        vaultStore = store
        return store
    }

    /// The developer switches are kept in memory, and their services already run.
    private func settingsRestored() {
        let settings = DeveloperSettings.restored()
        sshAgent?.setEnabled(settings.sshAgent)
        cliControl?.setEnabled(settings.commandLine)
        sshAgent?.clearApprovals()
    }

    /// Whether the account in iCloud can be looked up at all.
    var canUseCloudAccount: Bool {
        #if DEBUG
        if TestMode.isOn { return TestDriver.offersCloud }
        #endif
        return SyncController.hasCloudKitEntitlement
    }

    /// Called once, by the app delegate.
    func bootstrap() async {
        await core.boot()
        // The bridge serves only lock-state info until unlocked.
        let bridge = BrowserBridgeController(appState: self)
        bridge.start()
        browserBridge = bridge

        // SSH agent: serves vault SSH Key items over a Unix socket when enabled.
        // It exposes nothing while locked (keys are decrypted on demand).
        let agent = SSHAgentController(appState: self)
        agent.startIfEnabled()
        sshAgent = agent

        // CLI control channel: serves `passwards item get/list` to the local
        // CLI when enabled; secret reads are gated on Touch ID, locked otherwise.
        let cli = CLIControlController(appState: self)
        cli.startIfEnabled()
        cliControl = cli

        // Offer Touch ID when the app is launched or brought back to the
        // foreground while locked — NOT the instant you manually lock (locking
        // keeps the app active, so no activation fires). Mirrors 1Password 8.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.core.promptBiometricIfAppropriate()
                await self?.vaultStore?.tellAboutReturnedItems()
            }
        }
        // Cover the launch case directly, in case the first activation fired
        // before this observer was registered.
        if core.phase == .locked, NSApp.isActive {
            core.promptBiometricIfAppropriate()
        }
    }

    func promptBiometricIfAppropriate() { core.promptBiometricIfAppropriate() }

    // MARK: Forwarded lifecycle

    func openVaultAndRoute() async { await core.openVaultAndRoute() }
    func eraseVaultAndRestartOnboarding() async { await core.eraseVaultAndRestartOnboarding() }

    func retryOpeningVault() async {
        resetFailed = false
        await core.retryOpeningVault()
        if core.phase == .locked, NSApp.isActive { core.promptBiometricIfAppropriate() }
    }

    func createAccount(email: String, password: String, allowingSeparateAccount: Bool = false) async throws -> OnboardingResult {
        let result = try await core.createAccount(email: email, password: password, allowingSeparateAccount: allowingSeparateAccount)
        newAccount = result
        core.startAutoLockDuringOnboarding() // the Secret Key is on screen next
        return result
    }
    func finishOnboarding() {
        newAccount = nil
        core.finishOnboarding()
    }
    func signInToExistingAccount(remote: AccountCrypto.AccountKeyRecord, password: String, typedSecretKey: String) async throws {
        try await core.signInToExistingAccount(remote: remote, password: password, typedSecretKey: typedSecretKey)
    }
    func unlock(password: String, typedSecretKey: String? = nil) async throws {
        try await core.unlock(password: password, typedSecretKey: typedSecretKey)
    }
    func changeAccountPassword(current: String, new: String) async throws {
        try await core.changeAccountPassword(current: current, new: new)
    }
    func verifyAccountPassword(_ password: String) async -> Bool {
        await core.verifyAccountPassword(password)
    }
    func createRecoveryCode(currentPassword: String) async throws -> RecoveryCode {
        try await core.createRecoveryCode(currentPassword: currentPassword)
    }
    func revealRecoveryCode() async -> String? { await core.revealRecoveryCode() }
    func disableRecovery() async throws { try await core.disableRecovery() }
    func recoverWithCode(_ code: String, newPassword: String) async throws {
        try await core.recoverWithCode(code, newPassword: newPassword)
    }
    /// `missingFiles`: titles of items with an attached file that couldn't be included.
    func makeBackup(includeRecovery: Bool = true) async throws -> (data: Data, missingFiles: [String]) {
        try await core.makeBackup(includeRecovery: includeRecovery)
    }
    func restoreBackup(fileData: Data, password: String, typedSecretKey: String) async throws {
        try await offeringTouchIDAgain {
            try await core.restoreBackup(fileData: fileData, password: password, typedSecretKey: typedSecretKey)
        }
    }
    func restoreBackup(fileData: Data, recoveryCode: String, newPassword: String) async throws {
        try await offeringTouchIDAgain {
            try await core.restoreBackup(fileData: fileData, recoveryCode: recoveryCode, newPassword: newPassword)
        }
    }
    /// A restore turns Touch ID off, because its key belongs to the replaced vault. If
    /// the vault locked meanwhile, the question comes after the next unlock.
    private func offeringTouchIDAgain(after restore: () async throws -> Void) async throws {
        let wasOn = BiometricUnlock.isOn
        try await restore()
        guard wasOn, BiometricUnlock.isAvailable, !BiometricUnlock.isOn else { return }
        offersTouchID = true
        AppWindows.shared.showMain() // it asks there, not in Settings
    }
    @discardableResult
    func unlockWithTouchID() async -> Bool { await core.unlockWithTouchID() }
    func lock() { core.lock() }
}

extension View {
    /// Runs `clear` whenever the vault locks. For views outside the main window,
    /// which stay on screen after a lock.
    func onLock(_ appState: AppState, perform clear: @escaping () -> Void) -> some View {
        onChange(of: appState.core.lockCount) { clear() }
    }
}

/// macOS pasteboard adapter for the shared `PasteboardService` seam.
struct MacPasteboardService: PasteboardService {
    func copy(_ value: String, concealed: Bool) { ClipboardManager.copy(value, concealed: concealed) }
    func clearSecret() { ClipboardManager.clearOnLock() }
}
