import CryptoKit
import Foundation
import Testing
import PasswardsCore
@testable import PasswardsOrchestration

/// Stands in for the Keychain.
final class MemoryBlobs: BlobStore, @unchecked Sendable {
    struct Full: Error {}
    var items: [String: Data] = [:]
    var isFull = false
    func save(_ data: Data, service: String, account: String) throws {
        if isFull { throw Full() }
        items["\(service)|\(account)"] = data
    }
    func load(service: String, account: String) -> Data? { items["\(service)|\(account)"] }
    func delete(service: String, account: String) { items["\(service)|\(account)"] = nil }
}

@Suite("Protected settings", .serialized) @MainActor
final class SecureSettingsTests {
    private let suite = "secure-settings-test-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let blobs = MemoryBlobs()
    private let master = SymmetricKey(size: .bits256)
    private let settings: SecureSettings

    init() {
        defaults = UserDefaults(suiteName: suite)!
        settings = SecureSettings(keys: ["idle", "sleep", "last"], defaults: defaults, blobs: blobs)
    }
    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    private func restore(signedBefore: Bool = true, key: SymmetricKey? = nil) -> [String] {
        settings.restoreChanged(masterKey: key ?? master, accountID: "A", signedBefore: signedBefore)
    }
    /// One unlock during which `changes` are made in the app.
    private func unlocked(_ changes: () -> Void = {}) {
        settings.begin(masterKey: master, accountID: "A")
        changes()
        settings.end()
    }

    @Test func firstUseTakesOverCurrentSettings() {
        defaults.set(30, forKey: "idle")
        #expect(restore(signedBefore: false).isEmpty)
        unlocked()
        #expect(restore().isEmpty)
        #expect(defaults.integer(forKey: "idle") == 30)
    }

    @Test func changesWhileUnlockedAreKept() {
        unlocked {
            defaults.set(5, forKey: "idle")
            defaults.set(Date(timeIntervalSince1970: 1_000.25), forKey: "last")
        }
        #expect(restore().isEmpty)
        #expect(defaults.integer(forKey: "idle") == 5)
    }

    @Test func changesWhileLockedAreUndone() {
        defaults.set(5, forKey: "idle")
        defaults.set(true, forKey: "sleep")
        unlocked()
        defaults.set(0, forKey: "idle")
        defaults.removeObject(forKey: "sleep")
        defaults.set(Date(), forKey: "last")
        #expect(restore() == ["idle", "sleep", "last"])
        #expect(defaults.integer(forKey: "idle") == 5)
        #expect(defaults.bool(forKey: "sleep"))
        #expect(defaults.object(forKey: "last") == nil)
        #expect(restore().isEmpty)
    }

    /// Waits without a run loop, so the change is only noticed afterwards.
    private func fromOutside(_ arguments: String...) throws {
        let process = Process(), done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = arguments
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        done.wait()
    }

    @Test("Another program's change while unlocked is undone, whatever the app writes next")
    func changedFromOutsideWhileUnlocked() async throws {
        defaults.set(5, forKey: "idle")
        var restored: [String] = []
        settings.onRestored = { restored += $0 }
        settings.begin(masterKey: master, accountID: "A")

        try fromOutside("write", suite, "idle", "-int", "0")
        defaults.set("x", forKey: "windowFrame")
        #expect(defaults.integer(forKey: "idle") == 5)

        // Without anything happening in the app.
        try fromOutside("write", suite, "sleep", "-bool", "true")
        for _ in 0..<100 where defaults.object(forKey: "sleep") != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(defaults.object(forKey: "sleep") == nil)
        #expect(restored == ["idle", "sleep"])

        // The app's own changes still count, also right after that and from a view's binding.
        defaults.set(7, forKey: "idle")
        defaults.set(true, forKey: "sleep")
        try await Task.sleep(for: .milliseconds(100))
        settings.end()
        #expect(restore().isEmpty)
        #expect(defaults.integer(forKey: "idle") == 7)
        #expect(restored.count == 2)
    }

    @Test("A change made in the app away from the main thread counts as the app's")
    func changedOnAnotherThread() async throws {
        settings.begin(masterKey: master, accountID: "A")
        nonisolated(unsafe) let defaults = defaults
        await Task.detached { defaults.set(9, forKey: "idle") }.value
        try await Task.sleep(for: .milliseconds(400))
        #expect(defaults.integer(forKey: "idle") == 9)
        settings.end()
        #expect(restore().isEmpty)
    }

    @Test func tamperedOrRemovedCopyMeansDefaults() {
        defaults.set(0, forKey: "idle")
        unlocked()
        let good = blobs.items
        blobs.items = good.mapValues { Data($0.dropLast(3)) }
        #expect(restore() == ["idle"])
        #expect(defaults.object(forKey: "idle") == nil)

        defaults.set(0, forKey: "idle")
        blobs.items = [:]
        #expect(restore() == ["idle"])

        // Signed with another vault's key.
        defaults.set(0, forKey: "idle")
        blobs.items = good
        #expect(restore(key: SymmetricKey(size: .bits256)) == ["idle"])
    }

    /// `defaults write -g` shows through when the app's own value is removed.
    @Test func valueForAllAppsIsOverruled() {
        let everywhere = "secure-settings-global-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: everywhere) }
        let real = SecureSettings(defaults: defaults, blobs: blobs)
        real.begin(masterKey: master, accountID: "A")
        real.end()
        UserDefaults(suiteName: everywhere)!.set(false, forKey: SettingsKeys.lockOnSleep)
        defaults.addSuite(named: everywhere)
        #expect(defaults.object(forKey: SettingsKeys.lockOnSleep) as? Bool == false)
        #expect(real.restoreChanged(masterKey: master, accountID: "A", signedBefore: true) == [SettingsKeys.lockOnSleep])
        #expect(defaults.object(forKey: SettingsKeys.lockOnSleep) as? Bool == true)
    }

    /// The same while unlocked, by a real other program. It used to end in endless recursion.
    @Test func valueForAllAppsIsOverruledWhileUnlocked() async throws {
        let everywhere = "secure-settings-global-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: everywhere) }
        defaults.addSuite(named: everywhere)
        let real = SecureSettings(defaults: defaults, blobs: blobs)
        var notices: [[String]] = []
        real.onRestored = { notices.append($0) }
        real.begin(masterKey: master, accountID: "A")
        defer { real.end() }
        let program = try Process.run(
            URL(filePath: "/usr/bin/defaults"), arguments: ["write", everywhere, SettingsKeys.alwaysShowPasswords, "-bool", "true"])
        program.waitUntilExit()
        for _ in 0..<100 where notices.isEmpty {
            defaults.set(UUID().uuidString, forKey: "unrelated")
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(notices == [[SettingsKeys.alwaysShowPasswords]])
        #expect(defaults.bool(forKey: SettingsKeys.alwaysShowPasswords) == false)
        defaults.set(1, forKey: "unrelated")
        #expect(notices.count == 1)
    }

    @Test func everyProtectedSettingHasAFallback() {
        #expect(Set(SecureSettings.fallbacks.keys) == Set(SecureSettings.protectedKeys))
    }

    @Test func settingAddedInALaterVersionIsTakenOver() {
        unlocked()
        defaults.set(true, forKey: "new")
        let later = SecureSettings(keys: ["idle", "sleep", "last", "new"], defaults: defaults, blobs: blobs)
        #expect(later.restoreChanged(masterKey: master, accountID: "A", signedBefore: true).isEmpty)
        #expect(defaults.bool(forKey: "new"))
    }

    @Test func reportsWhenTheCopyCantBeStored() {
        blobs.isFull = true
        #expect(!settings.begin(masterKey: master, accountID: "A"))
        blobs.isFull = false
        #expect(settings.begin(masterKey: master, accountID: "A"))
        settings.end()
    }
}
