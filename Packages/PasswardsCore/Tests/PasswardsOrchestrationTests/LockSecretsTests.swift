import Testing
import Foundation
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
        let result = await core.whileUnlocked { core.lock(); core.finishOnboarding(); return "secret" }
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
