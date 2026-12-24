import Testing
import CloudKit
import PasswardsCore
@testable import PasswardsOrchestration

@Suite("Account controller") @MainActor
struct AccountControllerTests {
    private struct NoPasteboard: PasteboardService {
        func copy(_ value: String, concealed: Bool) {}
        func clearSecret() {}
    }
    private final class NoAutoLock: AutoLockService {
        var onShouldLock: (() -> Void)?
        func start() {}
        func stop() {}
    }

    private func controller(_ lookup: @escaping AccountController.RemoteAccountLookup) -> AccountController {
        AccountController(sync: SyncController(), autoLock: NoAutoLock(), pasteboard: NoPasteboard(), remoteAccountLookup: lookup)
    }

    @Test func detectsExistingCloudAccount() async throws {
        let account = try AccountCrypto.createAccount(email: "t@example.com", password: "pw", iterations: 1000)
        #expect(await controller { account.record }.cloudHasAccount())
        #expect(await !controller { nil }.cloudHasAccount())
        // Offline or signed out of iCloud must not block onboarding.
        #expect(await !controller { throw CKError(.networkUnavailable) }.cloudHasAccount())
    }
}
