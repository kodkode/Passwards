import CryptoKit
import Foundation
import Testing
import PasswardsCore
@testable import PasswardsOrchestration

/// The whole way from the lock screen's Touch ID button to an open vault. The settings
/// are those of the test process.
@Suite("Touch ID while the password is due", .serialized) @MainActor
final class TouchIDDueTests {
    private struct NoPasteboard: PasteboardService {
        func copy(_ value: String, concealed: Bool) {}
        func clearSecret() {}
    }
    private final class NoAutoLock: AutoLockService {
        var onShouldLock: (() -> Void)?
        func start() {}
        func stop() {}
    }

    private let defaults = UserDefaults.standard
    private let keys = [SettingsKeys.lastPasswordUnlock, SettingsKeys.requirePasswordAfterHours]
    private let hardware = FakeTouchID()
    private let blobs = MemoryBlobs()
    private let master = SymmetricKey(size: .bits256)
    private var touchID: TouchIDUnlock { TouchIDUnlock(hardware: hardware, blobs: blobs) }
    private var settings: SecureSettings { SecureSettings(keys: keys, blobs: blobs) }

    deinit { for key in keys { UserDefaults.standard.removeObject(forKey: key) } }

    /// Locked, with Touch ID on and the password last typed `hoursAgo`, asked for every
    /// hour. The settings are signed, as they are after every unlock.
    private func locked(hoursAgo: Double, protected: Bool = true) async throws -> AccountController {
        try touchID.enroll(masterKey: master)
        let core = AccountController(
            sync: SyncController(), autoLock: NoAutoLock(), pasteboard: NoPasteboard(),
            previewDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            remoteAccountLookup: { nil }, biometrics: touchID, secureSettings: protected ? settings : nil)
        let database = try AppDatabase.inMemory()
        try await database.setSyncMetaValue(Data([1]), key: "settingsSigned")
        core.account = try JSONDecoder().decode(AccountRecord.self, from: Data(
            #"{"id":"A","email":"t@example.com","kdfSalt":"AAAA","kdfIterations":1,"encMasterKey":"AAAA","createdAt":0,"recoveryEnabled":false}"#.utf8))
        core.finishOnboarding()
        defaults.set(Date(), forKey: SettingsKeys.lastPasswordUnlock)
        core.lock()
        core.database = database
        defaults.set(Date(timeIntervalSinceNow: -hoursAgo * 3600), forKey: SettingsKeys.lastPasswordUnlock)
        defaults.set(1, forKey: SettingsKeys.requirePasswordAfterHours)
        let seal = settings
        seal.begin(masterKey: master, accountID: "A")
        seal.end()
        return core
    }

    @Test func opensInTime() async throws {
        let core = try await locked(hoursAgo: 0.5)
        #expect(core.touchIDStatus == .ready)
        #expect(await core.unlockWithTouchID())
        #expect(core.phase == .unlocked && core.restoredSettings.isEmpty)
    }

    @Test func keyIsGoneOnceThePasswordIsDue() async throws {
        let core = try await locked(hoursAgo: 2)
        core.pauseTouchIDIfDue()
        #expect(core.touchIDStatus == .passwordDue && !hardware.hasKey)
        #expect(await !core.unlockWithTouchID())
        core.resumeTouchID(master) // the password was typed
        #expect(hardware.hasKey && touchID.isEnrolled)
    }

    /// The date or the period was changed while Passwards wasn't running.
    @Test(arguments: [SettingsKeys.lastPasswordUnlock, SettingsKeys.requirePasswordAfterHours])
    func changedSettingsDoNotKeepItOpen(_ key: String) async throws {
        let core = try await locked(hoursAgo: 2)
        defaults.set(key == SettingsKeys.lastPasswordUnlock ? Date() as Any : 0, forKey: key)
        #expect(core.touchIDStatus == .ready) // looks fine until the vault key is there
        #expect(await !core.unlockWithTouchID())
        #expect(core.phase == .locked && core.restoredSettings == [key])
        #expect(core.touchIDStatus == .passwordDue && !hardware.hasKey)
        #expect(await core.keyStore.masterKey == nil)
    }

    @Test func removedSignatureDoesNotKeepItOpen() async throws {
        let core = try await locked(hoursAgo: 2)
        blobs.delete(service: SecureSettings.service, account: "A")
        defaults.set(Date(), forKey: SettingsKeys.lastPasswordUnlock)
        #expect(await !core.unlockWithTouchID())
        #expect(core.phase == .locked && core.touchIDStatus == .passwordDue)
    }

    /// On iOS the AutoFill extension uses the same key with its own time.
    @Test func neverRemovedWithoutProtectedSettings() async throws {
        let core = try await locked(hoursAgo: 0.5, protected: false)
        hardware.whileAsking = { UserDefaults.standard.set(Date.distantPast, forKey: SettingsKeys.lastPasswordUnlock) }
        _ = await core.unlockWithTouchID()
        #expect(core.phase == .locked) // still refused
        #expect(hardware.hasKey && !touchID.isPaused)
    }

    @Test func oneNoticeDoesNotSwallowTheOther() async throws {
        let core = try await locked(hoursAgo: 2)
        defaults.set(0, forKey: SettingsKeys.requirePasswordAfterHours)
        _ = await core.unlockWithTouchID()
        hardware.isBroken = true
        core.resumeTouchID(master)
        #expect(!core.restoredSettings.isEmpty && core.touchIDNotRestored == .failed)
        core.dismissRestoredSettings()
        #expect(core.restoredSettings.isEmpty && core.touchIDNotRestored == .failed)
        core.dismissTouchIDNotice()
        // Tried again with every activation, but said only once.
        core.resumeTouchID(master, afterPassword: false)
        #expect(core.touchIDNotRestored == nil && touchID.isPaused)
    }
}
