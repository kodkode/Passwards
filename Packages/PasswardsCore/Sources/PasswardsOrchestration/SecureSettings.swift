import CryptoKit
import Foundation
import PasswardsCore

/// Notices when another program has changed the settings that protect the vault.
///
/// The settings themselves stay in `UserDefaults`, which any program of this user can
/// write to. A copy is kept in the Keychain, signed with a key made from the master
/// key, so it can only be renewed while the vault is unlocked. Every change made in
/// the app while unlocked renews it. At the next unlock, a setting that differs from
/// the copy was changed from outside and gets its signed value back. While unlocked
/// that happens at once.
///
/// Settings changed while locked count as changed from outside, so the app must not
/// offer them then.
///
/// Mac only: on iOS the AutoFill extension shares the Keychain but not the settings.
@MainActor
public final class SecureSettings {
    /// Lock the vault when the Mac's screen is locked. Its own setting since 2026-12;
    /// before that `lockOnScreensaver` covered both.
    public static let lockOnScreenLock = "lockOnScreenLock"

    public static let protectedKeys = [
        SettingsKeys.idleLockMinutes, SettingsKeys.lockWhenBackgroundMinutes,
        SettingsKeys.lockOnSleep, SettingsKeys.lockOnScreensaver, lockOnScreenLock,
        SettingsKeys.requirePasswordAfterHours, SettingsKeys.lastPasswordUnlock,
        SettingsKeys.clipboardClearSeconds, SettingsKeys.concealPasswords,
        SettingsKeys.sshAgentEnabled, SettingsKeys.sshApprovalRequired, SettingsKeys.sshApprovalCacheSeconds,
        "sshApprovalScope", "sshApprovalDuration", "developerActivityEnabled",
        SettingsKeys.cliAccessEnabled, SettingsKeys.alwaysShowPasswords, SettingsKeys.holdOptionToReveal,
        SettingsKeys.alwaysShowWiFiQR, SettingsKeys.copiesCodeAfterFill,
        SettingsKeys.richIconsEnabled, // off means: don't contact the saved websites
    ]

    /// What the app does without a value, written out when removing a setting isn't
    /// enough: another program can also set it for all apps (`defaults write -g`).
    static let fallbacks: [String: Any] = [
        SettingsKeys.idleLockMinutes: 10, SettingsKeys.lockWhenBackgroundMinutes: 0,
        SettingsKeys.lockOnSleep: true, SettingsKeys.lockOnScreensaver: true, lockOnScreenLock: true,
        SettingsKeys.requirePasswordAfterHours: 72, SettingsKeys.lastPasswordUnlock: Date.distantPast,
        SettingsKeys.clipboardClearSeconds: 90, SettingsKeys.concealPasswords: true,
        SettingsKeys.sshAgentEnabled: false, SettingsKeys.sshApprovalRequired: true, SettingsKeys.sshApprovalCacheSeconds: 0,
        "sshApprovalScope": "everyRequest", "sshApprovalDuration": 0, "developerActivityEnabled": true,
        SettingsKeys.cliAccessEnabled: false, SettingsKeys.alwaysShowPasswords: false, SettingsKeys.holdOptionToReveal: false,
        SettingsKeys.alwaysShowWiFiQR: false, SettingsKeys.copiesCodeAfterFill: false,
        SettingsKeys.richIconsEnabled: true,
    ]

    static let service = "com.michael.passwards.settings-seal"

    private struct Record: Codable {
        /// A property list of the values; a setting still at its default is absent.
        var values: Data
        /// The settings it covers, so that one added in a later version isn't
        /// mistaken for a changed one.
        var keys: [String]
        var signature: Data
    }

    private let keys: [String]
    private let defaults: UserDefaults
    private let blobs: any BlobStore
    private var signing: (key: SymmetricKey, accountID: String)?
    /// The settings as the app last had them, and whether the signed copy has them too.
    private var trusted: [String: Any] = [:]
    private var isStored = false
    private var isPuttingBack = false
    private var watch: DefaultsWatch?
    /// Called with the settings that were just put back while unlocked.
    var onRestored: (([String]) -> Void)?

    public init(keys: [String] = protectedKeys, defaults: UserDefaults = .standard, blobs: any BlobStore = KeychainBlobs()) {
        self.keys = keys
        self.defaults = defaults
        self.blobs = blobs
    }

    // MARK: At unlock

    /// Puts back the settings that were changed from outside and returns their keys.
    /// Without a signed copy yet (first use, new vault) the current ones are taken over.
    /// If the copy itself was tampered with, or is gone although there was one
    /// (`signedBefore`), all of them go back to their defaults.
    public func restoreChanged(masterKey: SymmetricKey, accountID: String, signedBefore: Bool) -> [String] {
        let stored = try? blobs.load(service: Self.service, account: accountID)
        guard stored != nil || signedBefore else { return [] }
        let key = Self.signingKey(masterKey)
        let trusted: [String: Any]
        let covered: Set<String>
        if let stored, let record = try? PropertyListDecoder().decode(Record.self, from: stored),
           HMAC<SHA256>.isValidAuthenticationCode(record.signature, authenticating: Self.message(record, accountID), using: key),
           let values = try? PropertyListSerialization.propertyList(from: record.values, format: nil) as? [String: Any] {
            trusted = values
            covered = Set(record.keys)
        } else {
            trusted = [:]
            covered = Set(keys)
        }
        let changed = keys.filter { covered.contains($0) && !Self.isSame(defaults.object(forKey: $0), trusted[$0]) }
        guard !changed.isEmpty else { return [] }
        putBack(changed, from: trusted)
        return changed
    }

    private func putBack(_ changed: [String], from trusted: [String: Any]) {
        // A launch argument would win over the stored value.
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if changed.contains(where: { arguments[$0] != nil }) {
            changed.forEach { arguments[$0] = nil }
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        for key in changed {
            if let value = trusted[key] { defaults.set(value, forKey: key); continue }
            defaults.removeObject(forKey: key)
            if defaults.object(forKey: key) != nil { defaults.set(Self.fallbacks[key], forKey: key) }
        }
    }

    /// Signs the current settings, and again after every change made in the app, until
    /// `end`. False if the signed copy couldn't be stored.
    @discardableResult
    public func begin(masterKey: SymmetricKey, accountID: String) -> Bool {
        end()
        signing = (Self.signingKey(masterKey), accountID)
        for key in keys { trusted[key] = defaults.object(forKey: key) }
        store()
        watch = DefaultsWatch(defaults, keys: keys) { [weak self] in self?.changed(inApp: $0) }
        return isStored
    }

    /// On lock: from here on, nothing can be signed.
    public func end() {
        watch?.stop()
        watch = nil
        signing = nil
        trusted = [:]
        isStored = false
    }

    /// Signs the settings the app changed, and puts back any other that is different.
    private func changed(inApp: Set<String>) {
        guard signing != nil, !isPuttingBack else { return }
        let different = keys.filter { !Self.isSame(defaults.object(forKey: $0), trusted[$0]) }
        for key in different where inApp.contains(key) {
            trusted[key] = defaults.object(forKey: key)
            isStored = false
        }
        store()
        let foreign = different.filter { !inApp.contains($0) }
        guard !foreign.isEmpty else { return }
        isPuttingBack = true // each step reports a change of its own
        putBack(foreign, from: trusted)
        isPuttingBack = false
        // Where a fallback had to be written, that is the value from now on.
        for key in foreign where !Self.isSame(defaults.object(forKey: key), trusted[key]) {
            trusted[key] = defaults.object(forKey: key)
            isStored = false
        }
        store()
        onRestored?(foreign)
    }

    /// Forgets the signed copy of a vault that was removed from this device.
    public func forget(accountID: String) {
        blobs.delete(service: Self.service, account: accountID)
    }

    /// The same for every vault, for when it isn't known which one was here.
    public static func forgetAll() { KeychainStore.deleteAll(service: service) }

    // MARK: Signing

    private func store() {
        guard let signing, !isStored,
              let data = try? PropertyListSerialization.data(fromPropertyList: trusted, format: .binary, options: 0) else { return }
        var record = Record(values: data, keys: keys, signature: Data())
        record.signature = Data(HMAC<SHA256>.authenticationCode(for: Self.message(record, signing.accountID), using: signing.key))
        guard let encoded = try? PropertyListEncoder().encode(record) else { return }
        isStored = true // first: in the test app the "Keychain" is in the defaults too
        do {
            try blobs.save(encoded, service: Self.service, account: signing.accountID)
        } catch {
            isStored = false // the next change tries again
        }
    }

    private static func signingKey(_ masterKey: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: masterKey, info: Data("passwards settings seal v1".utf8), outputByteCount: 32)
    }

    private static func message(_ record: Record, _ accountID: String) -> Data {
        Data(([accountID] + record.keys).joined(separator: "\n").utf8) + [0] + record.values
    }

    private static func isSame(_ a: Any?, _ b: Any?) -> Bool {
        guard let a = a as? NSObject, let b = b as? NSObject else { return a == nil && b == nil }
        return a.isEqual(b)
    }
}

/// Tells changes made in this app from those another program made with `defaults write`.
/// Key-value observing reports both. Only for the app's own does
/// `UserDefaults.didChangeNotification` follow, in the same call. (A change from outside
/// passes for the app's own if the app writes a setting in the instant after the report.)
private final class DefaultsWatch: NSObject, @unchecked Sendable {
    private let defaults: UserDefaults
    private let keys: [String]
    private let handler: @MainActor (Set<String>) -> Void
    private let lock = NSLock()
    /// Reported by key-value observing, and nothing else yet.
    private var reported: Set<String> = []
    /// Changed by the app, and not handed over yet.
    private var own: Set<String> = []
    private var observer: NSObjectProtocol?

    init(_ defaults: UserDefaults, keys: [String], handler: @escaping @MainActor (Set<String>) -> Void) {
        self.defaults = defaults
        self.keys = keys
        self.handler = handler
        super.init()
        for key in keys { defaults.addObserver(self, forKeyPath: key, context: nil) }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { [weak self] _ in
            guard let self else { return }
            lock.withLock {
                own.formUnion(reported)
                reported = []
            }
            // At once where possible, so a crash can't come in between.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self.handOver() }
            } else {
                Task { @MainActor in self.handOver() }
            }
        }
    }

    deinit { stop() }

    func stop() {
        guard let observer else { return }
        NotificationCenter.default.removeObserver(observer)
        self.observer = nil
        for key in keys { defaults.removeObserver(self, forKeyPath: key) }
    }

    @MainActor private func handOver() {
        guard observer != nil else { return }
        handler(lock.withLock {
            defer { own = [] }
            return own
        })
    }

    override func observeValue(forKeyPath key: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard let key else { return }
        lock.withLock { _ = reported.insert(key) }
        // On the main thread, the notification has come by the time a new task runs.
        let wait = Thread.isMainThread ? Duration.zero : .milliseconds(200)
        Task { @MainActor [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard let self else { return }
            let isForeign = lock.withLock {
                defer { reported.remove(key) }
                return reported.contains(key)
            }
            if isForeign { handOver() }
        }
    }
}
