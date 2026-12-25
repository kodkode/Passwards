import CloudKit
import CoreGraphics
import Foundation
import Testing
import PasswardsCore
@testable import PasswardsOrchestration

@Suite("Quick Access")
struct QuickAccessTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ title: String, website: String? = nil, favorite: Bool = false, changedDaysAgo days: Double = 100) -> ItemSummary {
        var overview = ItemOverview(title: title, category: .login)
        overview.isFavorite = favorite
        if let website { overview.urls = [website] }
        let date = now.addingTimeInterval(-days * 86400)
        return ItemSummary(id: title, vaultID: "v", overview: overview, createdAt: date, updatedAt: date, trashedAt: nil)
    }
    private func used(_ count: Int, daysAgo: Double) -> ItemUsage {
        ItemUsage(lastUsed: now.addingTimeInterval(-daysAgo * 86400), count: count)
    }
    private func titles(_ items: [ItemSummary], usage: [String: ItemUsage] = [:], app: String? = nil) -> [String] {
        QuickAccessLogic.suggestions(items, usage: usage, frontApp: app, now: now).map(\.id)
    }

    @Test func suggestsFrontAppThenUsedThenFavorites() {
        let items = [item("Bank", favorite: true), item("Work chat", website: "https://acme.slack.com"), item("Mail"), item("Forum")]
        let usage = ["Mail": used(9, daysAgo: 1), "Forum": used(1, daysAgo: 0), "Bank": used(1, daysAgo: 90)]
        #expect(titles(items, usage: usage, app: "Slack") == ["Work chat", "Mail", "Forum", "Bank"])
        #expect(titles(items, app: "Finder").first == "Bank")
    }

    @Test func recentUseBeatsOldHabits() {
        #expect(QuickAccessLogic.score(used(1, daysAgo: 0), now: now) > QuickAccessLogic.score(used(50, daysAgo: 60), now: now))
        #expect(QuickAccessLogic.score(used(8, daysAgo: 0), now: now) > QuickAccessLogic.score(used(1, daysAgo: 0), now: now))
    }

    @Test func topsUpWithRecentlyChangedItems() {
        let items = (0..<20).map { item("Item \($0)", changedDaysAgo: Double($0)) }
        #expect(titles(items) == (0..<8).map { "Item \($0)" })
        #expect(titles([]).isEmpty)
    }

    @Test func appNamesMatchWholeWordsOnly() {
        func matches(_ item: ItemSummary, _ app: String) -> Bool { QuickAccessLogic.matches(item.overview, app: app) }
        #expect(matches(item("Zoom"), "zoom"))
        #expect(matches(item("Meetings", website: "https://us02web.zoom.us/j/1"), "zoom.us"))
        #expect(matches(item("Slack (work)"), "Slack"))
        #expect(!matches(item("Slackline shop"), "Slack"))
        #expect(!matches(item("Anything"), ""))
    }

    @Test func escapeGoesBackThenClearsThenCloses() {
        #expect(QuickAccessLogic.escape(isShowingItem: true, text: "x") == .back)
        #expect(QuickAccessLogic.escape(isShowingItem: false, text: "x") == .clear)
        #expect(QuickAccessLogic.escape(isShowingItem: false, text: "") == .close)
    }

    @Test func selectionWraps() {
        #expect(QuickAccessLogic.step(from: 0, by: -1, count: 3) == 2)
        #expect(QuickAccessLogic.step(from: 2, by: 1, count: 3) == 0)
        #expect(QuickAccessLogic.step(from: 5, by: 1, count: 0) == 0)
    }

    @Test func positionKeepsTheTopAndStaysOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let position = QuickAccessLogic.Position(of: CGRect(x: 100, y: 300, width: 500, height: 200), on: screen)
        // Grown by 100: the top stays where it was.
        #expect(position.frame(size: CGSize(width: 500, height: 300), on: screen) == CGRect(x: 100, y: 200, width: 500, height: 300))
        // A smaller display to the left.
        let small = CGRect(x: -400, y: 0, width: 400, height: 300)
        #expect(small.contains(position.frame(size: CGSize(width: 390, height: 290), on: small)))
        let far = QuickAccessLogic.Position(x: 5000, down: 5000).frame(size: CGSize(width: 500, height: 300), on: screen)
        #expect(screen.contains(far))
    }
}

@Suite("Unlock messages")
struct UnlockMessageTests {
    private func text(
        failure: String? = nil, problem: AccountController.BiometricProblem? = nil,
        touchID: AccountController.TouchIDStatus = .off, reason: LockReason? = nil
    ) -> String? {
        UnlockMessage.text(failure: failure, problem: problem, touchID: touchID, reason: reason)
    }

    @Test func saysWhyItLocked() {
        #expect(text(reason: .manual) == nil)
        #expect(text(reason: nil) == nil)
        for reason in [LockReason.idle, .sleep, .screenLocked, .screensaver, .background] {
            #expect(text(reason: reason)?.hasPrefix("Locked") == true)
        }
    }

    @Test func theMostUsefulMessageWins() {
        #expect(text(failure: "wrong", problem: .lockedOut, touchID: .passwordDue, reason: .idle) == "wrong")
        #expect(text(touchID: .passwordDue, reason: .idle)?.contains("keep using Touch ID") == true)
        #expect(text(problem: .fingerprintsChanged, touchID: .off, reason: .idle)?.contains("fingerprints") == true)
        #expect(text(touchID: .unavailable, reason: .idle)?.contains("available") == true)
        #expect(text(touchID: .ready, reason: .idle)?.hasPrefix("Locked") == true)
    }

    @Test func setupErrorsAreDistinct() {
        let errors: [Error] = [
            SyncController.LookupError.offline, SyncController.LookupError.notSignedIn,
            AccountController.UnlockError.wrongCredentials, AccountController.UnlockError.invalidSecretKeyFormat,
            AccountController.RecoveryError.invalidCode, AccountController.RecoveryError.noAccountFound,
            AccountController.RecoveryError.noRecoveryConfigured,
        ]
        #expect(Set(errors.map(UnlockMessage.setupFailure)).count == errors.count)
        // The lookup itself throws CloudKit's error, which iOS reads as such.
        #expect(UnlockMessage.setupFailure(CKError(.networkFailure)) == UnlockMessage.setupFailure(SyncController.LookupError.offline))
        #expect(UnlockMessage.setupFailure(CKError(.notAuthenticated)) == UnlockMessage.setupFailure(SyncController.LookupError.notSignedIn))
        // The smoke test looks for this word.
        #expect(UnlockMessage.unlockFailure(AccountController.UnlockError.wrongCredentials).contains("incorrect"))
    }
}
