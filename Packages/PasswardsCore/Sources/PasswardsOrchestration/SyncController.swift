import CloudKit
import Foundation
import Observation
import PasswardsCore
import Security

/// App-side wrapper around the core SyncEngine: entitlement detection,
/// status for the sidebar, and change kicks after local mutations.
///
/// Lives in PasswardsOrchestration so both the macOS and iOS apps share one
/// sync wrapper. Explicitly `@MainActor` because this package target has no
/// default actor isolation (the app targets set `SWIFT_DEFAULT_ACTOR_ISOLATION
/// = MainActor`, which doesn't apply here).
@MainActor
@Observable
public final class SyncController {
    public static let containerIdentifier = "iCloud.com.michael.twopassword"

    public enum DisplayStatus: Equatable {
        case disabled        // no entitlement or user turned sync off
        case idle
        case syncing
        case error(String)
        case accountUnavailable
        case accountConflict // iCloud holds a different Passwards account
    }

    public private(set) var status: DisplayStatus = .disabled
    private var engine: SyncEngine?
    public var onRemoteChanges: (() -> Void)?
    /// For `AccountController`; the closure above belongs to the app.
    @ObservationIgnored var afterSync: (() -> Void)?

    public init() {}

    /// True when the running binary actually has the iCloud entitlement —
    /// CloudKit APIs crash (uncatchably) without it, so never touch them unless
    /// this returns true.
    public static var hasCloudKitEntitlement: Bool {
        if TestMode.isOn { return false }
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        guard let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) else {
            return false
        }
        if let services = value as? [String] {
            return services.contains("CloudKit")
        }
        return false
        #else
        // iOS builds always carry their declared entitlements, and CloudKit APIs
        // don't fault without one the way they do on macOS — so no runtime probe
        // is needed (and SecTaskCreateFromSelf is macOS-only). An unavailable
        // iCloud account is reported by CKSyncEngine as `.accountUnavailable`.
        return true
        #endif
    }

    public var syncEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "cloudSyncEnabled") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "cloudSyncEnabled")
            Task { if newValue { await start(database: lastDatabase) } else { await stop() } }
        }
    }

    private var lastDatabase: AppDatabase?
    /// Between `start` and `stop`, also where sync is off or unavailable.
    @ObservationIgnored private(set) var isStarted = false

    public func start(database: AppDatabase?) async {
        guard let database else { return }
        lastDatabase = database
        isStarted = true
        guard Self.hasCloudKitEntitlement, syncEnabled else {
            status = .disabled
            return
        }
        if engine == nil {
            let engine = SyncEngine(database: database, containerIdentifier: Self.containerIdentifier)
            self.engine = engine
            await engine.setStatusHandler { [weak self] engineStatus in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let wasSyncing = self.status == .syncing
                    switch engineStatus {
                    case .idle: self.status = .idle
                    case .syncing: self.status = .syncing
                    case .error(let message): self.status = .error(message)
                    case .accountUnavailable: self.status = .accountUnavailable
                    case .accountConflict: self.status = .accountConflict
                    }
                    // Also after a problem: what did arrive has to be shown.
                    if wasSyncing && self.status != .syncing {
                        self.onRemoteChanges?()
                        self.afterSync?()
                    }
                }
            }
            // The engine reports its own outcome (idle, error, conflict).
            status = .syncing
            await engine.start()
        }
        await engine?.manualSync()
    }

    public func stop() async {
        // Capture the engine BEFORE niling: `engine = nil` runs synchronously on
        // the MainActor, so a detached `Task { await engine?.stop() }` would read
        // a nil `self.engine` and never actually tear the engine down — leaving
        // the old CKSyncEngine alive (it retains us as its delegate) to keep
        // handling push events and re-persisting its state token. Awaiting the
        // captured engine's stop() releases it and breaks that retain cycle.
        let old = engine
        engine = nil
        isStarted = false
        status = .disabled
        await old?.stop()
    }

    /// Call after local mutations so pending rows get queued and pushed.
    public func kick() {
        guard let engine else { return }
        Task {
            await engine.enqueuePendingChanges()
            await engine.manualSync()
        }
    }

    /// Like `kick()` but awaits the push, so a caller can sequence on it — e.g.
    /// disabling recovery awaits this so the overwritten (un-openable) account
    /// record reaches iCloud before reporting done. A no-op when no engine is
    /// running: if sync was previously on (so a recovery blob already reached
    /// iCloud) and was then turned OFF, the stale cloud copy isn't overwritten
    /// here — it's replaced on the next sync, because the account record is
    /// always re-enqueued (see `SyncEngine.enqueuePendingChanges`).
    public func pushChangesAndWait() async {
        guard let engine else { return }
        await engine.enqueuePendingChanges()
        await engine.manualSync()
    }

    /// The other Passwards account in iCloud; nil if there is none (any more).
    public func otherCloudAccount() async throws -> OtherCloudAccount? {
        #if DEBUG
        if TestMode.isOn { return .init(id: "old", email: "tester@example.com", items: 12, lastChange: Date(timeIntervalSince1970: 1_780_000_000)) }
        #endif
        guard let engine else { throw LookupError.other("Sync is off.") }
        do { return try await engine.otherCloudAccount() } catch { throw LookupError(error) }
    }

    /// A replacement that failed. `hasBegun`: iCloud may already hold this account; then
    /// the next sync finishes it. Otherwise nothing was changed.
    public struct ReplacementFailure: Error {
        public let reason: LookupError
        public let hasBegun: Bool
    }

    /// Puts this vault in the place of the other account in iCloud, see
    /// `SyncEngine.replaceCloudAccount`, and starts syncing.
    public func replaceCloudAccount(_ old: String) async throws -> ReplacementOutcome {
        #if DEBUG
        if TestMode.isOn {
            try await Task.sleep(for: .seconds(1))
            if pretendsOffline { throw ReplacementFailure(reason: .offline, hasBegun: false) }
            status = .idle
            return .replaced
        }
        #endif
        guard let engine else { throw ReplacementFailure(reason: .other("Sync is off."), hasBegun: false) }
        let outcome: ReplacementOutcome
        do {
            outcome = try await engine.replaceCloudAccount(old)
        } catch {
            throw ReplacementFailure(reason: LookupError(error), hasBegun: (try? await engine.hasReplacement()) ?? true)
        }
        // Not awaited: uploading a large vault can take minutes.
        if outcome == .replaced { Task { await engine.manualSync() } }
        return outcome
    }

    #if DEBUG
    private var pretendsOffline = false
    /// For the test app, which has no iCloud.
    public func pretendConflict(offline: Bool) {
        guard TestMode.isOn else { return }
        pretendsOffline = offline
        status = .accountConflict
    }
    #endif

    /// Why iCloud couldn't be asked for the account.
    public enum LookupError: Error, Equatable {
        case offline
        case notSignedIn // to iCloud on this device
        case other(String)

        public init(_ error: Error) {
            switch (error as? CKError)?.code {
            case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy: self = .offline
            case .notAuthenticated, .accountTemporarilyUnavailable: self = .notSignedIn
            default: self = (error as? URLError) != nil ? .offline : .other(error.localizedDescription)
            }
        }
    }

    /// Fetch the remote account for the new-device sign-in flow. nil when iCloud has
    /// none; throws CloudKit's own error (see `LookupError`) when it couldn't be asked.
    public static func fetchRemoteAccount() async throws -> AccountCrypto.AccountKeyRecord? {
        guard hasCloudKitEntitlement else { return nil }
        return try await SyncEngine.fetchRemoteAccount(containerIdentifier: containerIdentifier)
    }
}
