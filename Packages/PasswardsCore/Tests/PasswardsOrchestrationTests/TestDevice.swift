import CryptoKit
import Foundation
import GRDB
@testable import PasswardsCore
@testable import PasswardsOrchestration

/// A made-up device: a folder with the vault, and its own Keychain and Touch ID.
/// `launch` starts the app on it, `copy` is what a crash at that moment would leave.
@MainActor
final class TestDevice {
    /// Can refuse to save and to read, and tells about every change.
    final class Keychain: BlobStore, @unchecked Sendable {
        struct Refused: Error {}
        var items: [String: Data] = [:]
        var refusesToSave = false, refusesToDelete = false
        /// As the real one can, for example while the Mac is locked.
        var reading = Reading.works
        enum Reading { case works, refused, looksEmpty }
        /// On the main thread, wherever the change is made.
        var onChange: () -> Void = {}
        private func tell() {
            if Thread.isMainThread { onChange() } else { DispatchQueue.main.sync { onChange() } }
        }

        func save(_ data: Data, service: String, account: String) throws {
            if refusesToSave { throw Refused() }
            items["\(service)|\(account)"] = data
            tell()
        }
        func load(service: String, account: String) throws -> Data? {
            if reading == .refused { throw Refused() }
            return reading == .works ? items["\(service)|\(account)"] : nil
        }
        func delete(service: String, account: String) {
            guard !refusesToDelete, items.removeValue(forKey: "\(service)|\(account)") != nil else { return }
            tell()
        }
    }

    private struct NoPasteboard: PasteboardService {
        func copy(_ value: String, concealed: Bool) {}
        func clearSecret() {}
    }
    private final class NoAutoLock: AutoLockService {
        var onShouldLock: (() -> Void)?
        func start() {}
        func stop() {}
    }

    nonisolated let folder: URL
    nonisolated let keychain = Keychain()
    nonisolated let hardware = FakeTouchID()
    nonisolated var files: URL { folder.appendingPathComponent("Attachments", isDirectory: true) }
    var touchID: TouchIDUnlock { TouchIDUnlock(hardware: hardware, blobs: keychain) }

    nonisolated init(folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("test-device-\(UUID().uuidString)")) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func openDatabase() throws -> AppDatabase {
        try AppDatabase(writer: DatabasePool(path: folder.appendingPathComponent("vault.sqlite").path), attachmentsDirectory: files)
    }

    func launch() async -> AccountController {
        let core = AccountController(
            sync: SyncController(), autoLock: NoAutoLock(), pasteboard: NoPasteboard(),
            previewDirectory: folder.appendingPathComponent("Previews"), remoteAccountLookup: { nil },
            biometrics: touchID, secretKeys: SecretKeys(blobs: keychain), openDatabase: { [unowned self] in try openDatabase() })
        await core.boot()
        return core
    }

    nonisolated func copy() throws -> TestDevice {
        let copy = try TestDevice()
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: copy.folder.appendingPathComponent(name))
        }
        copy.keychain.items = keychain.items
        copy.hardware.hasKey = hardware.hasKey
        return copy
    }
}

/// Calls back around every transaction that changed something.
final class CommitWatcher: TransactionObserver, @unchecked Sendable {
    var willCommit: () -> Void = {}
    var didCommit: (Database) -> Void = { _ in }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) {}
    func databaseWillCommit() throws { willCommit() }
    func databaseDidCommit(_ db: Database) { didCommit(db) }
    func databaseDidRollback(_ db: Database) {}
}
