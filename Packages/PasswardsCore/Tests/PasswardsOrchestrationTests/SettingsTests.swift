import Foundation
import PasswardsCore
import Testing
@testable import PasswardsOrchestration

@Suite("Settings")
struct SettingsTests {
    /// Real defaults would leave a file behind in ~/Library/Preferences.
    private final class MemoryDefaults: UserDefaults {
        var values: [String: Any] = [:]
        override func object(forKey key: String) -> Any? { values[key] }
        override func string(forKey key: String) -> String? { values[key] as? String }
        override func set(_ value: Any?, forKey key: String) { values[key] = value }
        override func set(_ value: Int, forKey key: String) { values[key] = value }
        override func set(_ value: Bool, forKey key: String) { values[key] = value }
    }

    private func defaults(_ values: [String: Any] = [:]) -> UserDefaults {
        let defaults = MemoryDefaults()
        defaults.values = values
        return defaults
    }

    @Test func storedPagesStillOpen() {
        #expect(SettingsPane(stored: "ssh agent") == .developer)
        #expect(SettingsPane(stored: "security") == .security)
        #expect(SettingsPane(stored: "gone") == .general)
        for tab in ["general", "appearance", "security", "privacy", "browser", "developer", "advanced"] {
            #expect(SettingsPane(stored: tab).rawValue == tab)
        }
    }

    @Test func newInstallIsBalanced() {
        let settings = LockSettings(from: defaults())
        #expect(settings.requirePasswordAfterHours == 72 && settings.idleMinutes == 10 && settings.backgroundMinutes == 0)
        #expect(UnlockPreset.matching(settings) == .balanced)
    }

    @Test("Locking the screen used to follow the screensaver switch, and does until it's set")
    func screenLockMigration() {
        #expect(LockSettings(from: defaults([SettingsKeys.lockOnSleep: false])).onScreenLock)
        #expect(!LockSettings(from: defaults([SettingsKeys.lockOnScreensaver: false])).onScreenLock)
        let own = LockSettings(from: defaults([SettingsKeys.lockOnScreensaver: false, SettingsKeys.lockOnScreenLock: true]))
        #expect(own.onScreenLock && !own.onScreensaver)
    }

    @Test(arguments: UnlockPreset.allCases)
    func presetsSurviveSaving(_ preset: UnlockPreset) {
        let defaults = defaults()
        preset.settings.save(to: defaults)
        #expect(UnlockPreset.matching(LockSettings(from: defaults)) == preset)
    }

    @Test func ownMixIsNoPreset() {
        var settings = UnlockPreset.strict.settings
        settings.idleMinutes = 7
        #expect(UnlockPreset.matching(settings) == nil)
    }

    @Test func deletedDefaultVaultIsAutomatic() {
        let vault = Vault(id: "work", attributes: VaultAttributes(name: "Work"))
        let chosen = defaults([SettingsKeys.defaultVaultID: "work"])
        #expect(SettingsKeys.defaultVaultID(among: [vault], in: chosen) == "work")
        #expect(SettingsKeys.defaultVaultID(among: [], in: chosen) == nil)
        #expect(SettingsKeys.defaultVaultID(among: [vault], in: defaults()) == nil)
    }
}

@Suite("Account checks")
struct AccountChecksTests {
    @Test func newPasswords() {
        #expect(NewPasswordProblem.check("short") == .tooShort)
        #expect(NewPasswordProblem.check("password123") == .tooWeak)
        let good = "lantern-zebra-orbit-canyon"
        #expect(NewPasswordProblem.check(good) == nil)
        #expect(NewPasswordProblem.check(good, current: good) == .sameAsCurrent)
    }

    @Test func signOutRisk() {
        func risk(_ hasUnsentChanges: Bool, _ sync: SyncController.DisplayStatus) -> SignOutRisk {
            SignOutRisk(hasUnsavedEdit: false, hasUnsentChanges: hasUnsentChanges, sync: sync)
        }
        #expect(risk(false, .idle) == .none && risk(false, .disabled) == .none && risk(false, .error("offline")) == .none)
        #expect(risk(true, .idle) == .unsentChanges && risk(true, .syncing) == .unsentChanges)
        #expect(risk(true, .disabled) == .onlyOnThisMac && risk(true, .error("offline")) == .onlyOnThisMac)
    }

    @Test("Another iCloud account may hold nothing of this vault, whatever was sent before")
    func signOutRiskWithAnotherCloudAccount() {
        for sync in [SyncController.DisplayStatus.accountConflict, .accountUnavailable] {
            #expect(SignOutRisk(hasUnsavedEdit: false, hasUnsentChanges: false, sync: sync) == .onlyOnThisMac)
        }
    }

    @Test func signOutRiskWithAnOpenEdit() {
        #expect(SignOutRisk(hasUnsavedEdit: true, hasUnsentChanges: false, sync: .idle) == .unsavedEdit)
        #expect(SignOutRisk(hasUnsavedEdit: true, hasUnsentChanges: true, sync: .disabled) == .unsavedEdit)
    }

    @Test func setupCodeRoundTrip() throws {
        let code = SetupCode(email: "first+last@example.com", secretKey: try SecretKey.generate())
        #expect(SetupCode(text: code.text) == code)
        #expect(SetupCode(text: code.text + "\n") == code)
        #expect(SetupCode(text: "https://example.com/?email=a@b.c&key=\(code.secretKey.formatted)") == nil)
        #expect(SetupCode(text: "passwards-setup://v1?email=a@b.c&key=A3-NOPE") == nil)
    }
}

@Suite("Help")
struct HelpLibraryTests {
    private let library = HelpLibrary(markdown: """
    <!-- GROUP: Start -->
    # Welcome
    Hello **there**, this is about keys.

    - one
      - nested
    1. Run this:

       ```bash
       # a comment, not an article
       ssh-add -l
       ```

    > Note one
    > goes on.

    # Shortcuts
    ## The `Main` Keys
    | Key | Does |
    | --- | --- |
    | `⌘F` | Search |
    <!-- GROUP: More -->
    # Welcome
    Second. See [keys](#the-main-keys).
    """)

    @Test func structure() {
        #expect(library.groups.map(\.name) == ["Start", "More"])
        #expect(library.articles.map(\.id) == ["welcome", "shortcuts", "welcome-2"])
        let items = library.articles[0].items
        #expect(items.map(\.isIndented) == [false, false, true, false, true, false])
        #expect(items[4].block == .code("# a comment, not an article\nssh-add -l"))
        guard case .callout(let note) = items[5].block else { Issue.record("no callout"); return }
        #expect(String(note.characters) == "Note one goes on.")
        guard case .table(let headers, let rows) = library.articles[1].items[1].block else { Issue.record("no table"); return }
        #expect(headers.count == 2 && rows.count == 1)
        guard case .heading(2, let heading) = library.articles[1].items[0].block else { Issue.record("no heading"); return }
        #expect(String(heading.characters) == "The Main Keys") // no backticks
    }

    @Test func search() {
        #expect(library.search("keys").map(\.id) == ["welcome", "shortcuts", "welcome-2"])
        #expect(library.search("shortcuts").first?.id == "shortcuts")
        #expect(library.search("ssh comment").map(\.id) == ["welcome"])
        #expect(library.search("  ").isEmpty && library.search("nothing here").isEmpty)
        #expect(library.search("there").first?.snippet.contains("there") == true)
    }

    @Test func links() throws {
        let target = try #require(library.target(ofLink: "the-main-keys"))
        #expect(target.article == "shortcuts" && target.item == 0)
        #expect(library.target(ofLink: "welcome-2")?.article == "welcome-2")
        #expect(library.target(ofLink: "nowhere") == nil)
    }
}
