import Testing
import Foundation
import CryptoKit
import PasswardsCore
@testable import PasswardsOrchestration

/// Secrets must not outlive a lock. No on-disk vault, keychain or clipboard is touched.
@Suite("Secrets after lock") @MainActor
struct LockSecretsTests {
    private final class Pasteboard: PasteboardService {
        var clears = 0
        func copy(_ value: String, concealed: Bool) {}
        func clearSecret() { clears += 1 }
    }
    private final class NoAutoLock: AutoLockService {
        var onShouldLock: (() -> Void)?
        func start() {}
        func stop() {}
    }

    private let previews = FileManager.default.temporaryDirectory.appendingPathComponent("lock-tests-\(UUID().uuidString)")
    private let pasteboard = Pasteboard()

    private func unlocked() -> AccountController {
        let core = AccountController(
            sync: SyncController(), autoLock: NoAutoLock(), pasteboard: pasteboard,
            previewDirectory: previews, remoteAccountLookup: { nil })
        core.finishOnboarding()
        return core
    }

    @Test func revealFinishesWhileUnlocked() async {
        #expect(await unlocked().whileUnlocked { "secret" } == "secret")
    }

    @Test("A reveal that finishes after a lock returns nothing")
    func revealDuringLock() async {
        let core = unlocked()
        let result = await core.whileUnlocked { core.lock(); return "secret" }
        #expect(result == nil)
        #expect(await core.whileUnlocked { "secret" } == nil)
    }

    @Test("Unlocking again doesn't bring an old reveal back")
    func revealAcrossRelock() async {
        let core = unlocked()
        let result = await core.whileUnlocked { core.lock(); core.enterUnlocked(); return "secret" }
        #expect(result == nil)
    }

    @Test func lockSignalsAndCleansUp() throws {
        let core = unlocked()
        try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
        try Data("plain".utf8).write(to: previews.appendingPathComponent("file.txt"))

        core.lock()
        #expect(core.lockCount == 1)
        #expect(pasteboard.clears == 1)
        #expect(!FileManager.default.fileExists(atPath: previews.path))

        core.lock() // already locked
        #expect(core.lockCount == 1)
    }

    @Test("Locking as the app leaves the screen keeps a copied password")
    func lockCanKeepClipboard() {
        let core = unlocked()
        core.lock(keepingClipboard: true)
        #expect(core.phase == .locked)
        #expect(pasteboard.clears == 0)
    }

    @Test("The lock screen knows why it locked, until the next unlock")
    func lockReason() {
        let core = unlocked()
        core.lock(reason: .idle)
        #expect(core.lockReason == .idle)
        core.lock() // already locked: the first reason stands
        #expect(core.lockReason == .idle)
        core.enterUnlocked()
        #expect(core.lockReason == nil)
        core.lock()
        #expect(core.lockReason == .manual)
    }

    @Test("The password is due after the chosen time, and when the last unlock lies in the future")
    func passwordDue() {
        let now = Date()
        func due(_ hoursAgo: Double?, every hours: Int) -> Bool {
            AccountController.isPasswordDue(lastUnlock: hoursAgo.map { now.addingTimeInterval(-$0 * 3600) }, hours: hours, now: now)
        }
        #expect(!due(1, every: 24))
        #expect(due(24, every: 24))
        #expect(due(nil, every: 24))
        #expect(due(-1, every: 24))
        #expect(!due(nil, every: 0) && !due(-1, every: 0)) // never
    }

    @Test("Finishing onboarding after an auto-lock doesn't open the vault")
    func onboardingCannotUndoLock() {
        let core = unlocked()
        core.lock()
        core.finishOnboarding()
        #expect(core.phase == .locked)
    }

    @Test func lockDropsKeys() async {
        let core = unlocked()
        await core.keyStore.setMasterKey(SymmetricKey(size: .bits256))
        core.lock()
        await core.waitForKeyRemoval()
        #expect(await !core.keyStore.isUnlocked)
    }

    @Test("A finished restore opens the vault with its key")
    func restoreUnlocks() async {
        let core = unlocked()
        #expect(await core.openRestoredVault(masterKey: SymmetricKey(size: .bits256), session: core.lockCount))
        #expect(core.phase == .unlocked)
        #expect(await core.keyStore.isUnlocked)
    }

    @Test("A lock during a restore leaves the vault locked, with no key", arguments: [false, true])
    func lockDuringRestore(unlockedAgain: Bool) async {
        let core = unlocked()
        let session = core.lockCount
        core.onVaultShouldRefresh = {
            core.lock()
            if unlockedAgain { core.enterUnlocked() }
        }
        #expect(await !core.openRestoredVault(masterKey: SymmetricKey(size: .bits256), session: session))
        #expect(core.phase == .locked)
        #expect(await !core.keyStore.isUnlocked)
    }

    @Test func purgingMissingPreviewsIsHarmless() {
        AccountController.purgePreviews(in: previews)
        #expect(!FileManager.default.fileExists(atPath: previews.path))
    }

    @Test func copiedSecretsAreConcealed() {
        for kind in [FieldKind.concealed, .otp, .sshKey, .unknown("passkey")] {
            #expect(ItemField(label: "", kind: kind).isSecretWhenCopied)
        }
        #expect(ItemField(label: "password", kind: .text, purpose: .password).isSecretWhenCopied)
        #expect(!ItemField(label: "username", kind: .text, purpose: .username).isSecretWhenCopied)
        #expect(!ItemField(label: "website", kind: .url).isSecretWhenCopied)
    }
}
