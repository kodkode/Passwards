import CloudKit
import CryptoKit
import Foundation
import Testing
import PasswardsCore
@testable import PasswardsOrchestration

final class FakeTouchID: TouchIDHardware, @unchecked Sendable {
    struct Broken: Error {}
    var finger = Data("one".utf8)
    var currentProblem: TouchIDUnlock.Problem?
    var isBroken = false
    var hasKey = false
    var whileAsking: () -> Void = {}

    func problem() -> TouchIDUnlock.Problem? { currentProblem }
    func fingerprints() -> Data? { currentProblem == nil ? finger : nil }
    func wrap(_ data: Data) throws -> Data {
        if isBroken { throw Broken() }
        hasKey = true
        return data
    }
    func unwrap(_ wrapped: Data, reason: String) async -> TouchIDUnlock.UnlockResult {
        whileAsking()
        return hasKey ? .success(SymmetricKey(data: wrapped)) : .invalidated
    }
    func removeKey() { hasKey = false }
}

@Suite("Touch ID") @MainActor
struct TouchIDTests {
    private let hardware = FakeTouchID()
    private let blobs = MemoryBlobs()
    private let master = SymmetricKey(size: .bits256)
    private var touchID: TouchIDUnlock { TouchIDUnlock(hardware: hardware, blobs: blobs) }

    @Test func pauseRemovesTheKeyAndResumeBringsItBack() async throws {
        try touchID.enroll(masterKey: master)
        #expect(touchID.isEnrolled && touchID.isOn)
        #expect(touchID.pause())
        #expect(!hardware.hasKey && !touchID.isEnrolled && touchID.isPaused && touchID.isOn)
        guard case .unavailable = await touchID.unlock() else { Issue.record("opened while paused"); return }

        guard case .resumed = touchID.resume(masterKey: master) else { Issue.record("not resumed"); return }
        #expect(touchID.isEnrolled && !touchID.isPaused)
        guard case .success(let key) = await touchID.unlock() else { Issue.record("didn't open"); return }
        #expect(key == master)
    }

    @Test func resumeRefusesNewFingerprints() throws {
        try touchID.enroll(masterKey: master)
        touchID.pause()
        hardware.finger = Data("two".utf8)
        guard case .fingerprintsChanged = touchID.resume(masterKey: master) else { Issue.record("resumed"); return }
        #expect(!touchID.isOn)
    }

    @Test func resumeWaitsForTheSensorAndRetriesAfterAFailure() throws {
        try touchID.enroll(masterKey: master)
        touchID.pause()
        hardware.currentProblem = .unavailable // the lid is closed
        guard case .later = touchID.resume(masterKey: master) else { Issue.record("not later"); return }
        hardware.currentProblem = nil
        hardware.isBroken = true
        guard case .failed = touchID.resume(masterKey: master) else { Issue.record("not failed"); return }
        #expect(touchID.isPaused && touchID.isOn)
        hardware.isBroken = false
        guard case .resumed = touchID.resume(masterKey: master) else { Issue.record("not resumed"); return }
    }

    /// Set up by a version that didn't store the fingerprints: stays as it was.
    @Test func pauseLeavesTouchIDAloneIfItCouldNotComeBack() async throws {
        hardware.currentProblem = .unavailable
        try touchID.enroll(masterKey: master)
        #expect(!touchID.pause())
        #expect(touchID.isEnrolled)
        hardware.currentProblem = nil
        _ = await touchID.unlock() // from here on they are known
        #expect(touchID.pause())
    }

    @Test func pauseKeepsTheKeyWhenItCantBeNoted() throws {
        try touchID.enroll(masterKey: master)
        blobs.isFull = true
        #expect(!touchID.pause())
        #expect(touchID.isEnrolled && hardware.hasKey)
    }

    @Test func disableWhilePausedStaysOff() throws {
        try touchID.enroll(masterKey: master)
        touchID.pause()
        touchID.disable()
        guard case .notPaused = touchID.resume(masterKey: master) else { Issue.record("came back"); return }
        #expect(!touchID.isOn)
    }

    @Test func cloudLookupErrors() {
        #expect(SyncController.LookupError(CKError(.networkUnavailable)) == .offline)
        #expect(SyncController.LookupError(URLError(.timedOut)) == .offline)
        #expect(SyncController.LookupError(CKError(.notAuthenticated)) == .notSignedIn)
    }
}
