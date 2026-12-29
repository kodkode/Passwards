#if DEBUG
import Foundation
import PasswardsCore
import PasswardsOrchestration

/// Launch options for the "Passwards Test" app (see `TestMode`):
/// `-testReset YES` starts with no vault, `-testSeed YES` creates the made-up
/// account and sample items, `-testUnlock YES` unlocks it.
///
/// To look at states that are hard to get to:
/// - `-testBiometrics success|cancel|wrong|lockedOut|changed|unavailable`, with an
///   optional delay (`success:3`): what the made-up fingerprint sensor answers.
/// - `-testTouchID YES`: Touch ID is turned on. `-testPasswordDue YES`: from the next
///   lock on, the account password has to be typed first. Both with `-testSeed` or `-testUnlock`.
/// - `-testTamper YES`: a protected setting was changed while locked. Needs the vault of
///   an earlier run.
/// - `-testScreen create|signIn|recover|databaseError`: starts on that setup screen.
/// - `-testCloud none|offline|notSignedIn|account`: offers signing in, and what the
///   made-up iCloud answers. `conflict`, `conflictOffline`: iCloud has another account;
///   replacing it works, or fails.
/// - `-testStartList YES`: keeps the Getting Started card after `-testSeed`.
/// - `-testMenuBar YES`: shows the menu bar icon.
/// - `-testCameBack <number>`: so many items came back after being deleted, because another
///   device had changed them. With `-testSeed` or `-testUnlock`.
enum TestDriver {
    static let email = "tester@example.com"
    /// Made up, and only ever used by the test app's throwaway vault.
    static let password = "correct-horse-test-only"

    private static func flag(_ name: String) -> Bool { UserDefaults.standard.bool(forKey: name) }

    private static var prepared = false

    /// Before the vault opens. Once per launch: reopening the window starts over.
    static func prepare() {
        guard TestMode.isOn, !prepared else { return }
        prepared = true
        if flag("testReset"), let domain = Bundle.main.bundleIdentifier {
            // Resolves inside the test app's own container; `TestMode` checked that.
            try? AppDatabase.destroyOnDiskVault()
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        if flag("testTamper") { UserDefaults.standard.set(0, forKey: SettingsKeys.idleLockMinutes) }
    }

    /// After the vault has opened.
    static func start(_ appState: AppState) async {
        guard TestMode.isOn else { return }
        do {
            if appState.phase == .onboarding, flag("testSeed") {
                _ = try await appState.createAccount(email: email, password: password)
                appState.finishOnboarding()
                try await seed(appState)
                await appState.ensureVaultStore().refresh()
                UserDefaults.standard.set(flag("testStartList"), forKey: StartList.settingKey)
                appState.offersTouchID = false
            } else if appState.phase == .locked, flag("testUnlock") {
                try await appState.unlock(password: password)
            }
            guard appState.phase == .unlocked else { return }
            if case let number = UserDefaults.standard.integer(forKey: "testCameBack"), number > 0, let items = appState.itemRepository {
                try await items.pretendReturned(items.allSummaries().prefix(number).map(\.id))
                await appState.ensureVaultStore().load()
            }
            if let cloud, cloud.hasPrefix("conflict") { appState.sync.pretendConflict(offline: cloud == "conflictOffline") }
            if flag("testTouchID") { try await appState.core.enableTouchID() }
            if flag("testPasswordDue") { UserDefaults.standard.set(Date.distantPast, forKey: SettingsKeys.lastPasswordUnlock) }
        } catch {
            fatalError("Test setup failed: \(error)")
        }
    }

    // MARK: Setup screens

    private static var screen: String? { TestMode.isOn ? UserDefaults.standard.string(forKey: "testScreen") : nil }
    private static var cloud: String? { TestMode.isOn ? UserDefaults.standard.string(forKey: "testCloud") : nil }

    static var showsDatabaseError: Bool { screen == "databaseError" }
    static var onboardingStep: OnboardingFlow.Step {
        switch screen {
        case "create": .create
        case "signIn": .signIn
        case "recover": .recover
        default: .welcome
        }
    }
    static var offersCloud: Bool { cloud != nil || screen == "signIn" || screen == "recover" }

    /// Stands in for looking up the account in iCloud.
    static func cloudAccount() async throws -> AccountCrypto.AccountKeyRecord? {
        guard let cloud else { return nil }
        try await Task.sleep(for: .seconds(1))
        switch cloud {
        case "offline": throw SyncController.LookupError.offline
        case "notSignedIn": throw SyncController.LookupError.notSignedIn
        case "account", "conflict", "conflictOffline": return try AccountCrypto.createAccount(email: email, password: password, iterations: 1000).record
        default: return nil
        }
    }

    // MARK: Sample items

    private static func seed(_ appState: AppState) async throws {
        guard let vaults = appState.vaultRepository, let saver = appState.core.itemSaver else { return }
        try await vaults.createVault(attributes: VaultAttributes(name: "Work", symbolName: "briefcase.fill", colorToken: "orange"))
        let all = try await vaults.allVaults()
        guard let personal = all.first(where: { $0.attributes.name == "Personal" }),
              let work = all.first(where: { $0.attributes.name == "Work" }) else { return }

        // One item of every category, with a value in every text-like field.
        for (index, category) in PasswardsCore.Category.allCases.enumerated() {
            var item = VaultItem(vaultID: index.isMultiple(of: 3) ? work.id : personal.id)
            item.overview.title = "Sample \(category.displayName)"
            item.overview.category = category
            item.overview.isFavorite = index == 1
            item.overview.tags = index == 0 ? ["Sample", "Sample/Nested"] : index == 4 ? ["Travel"] : []
            item.details = ItemDetails(sections: CategoryTemplates.template(for: category))
            for s in item.details.sections.indices {
                for f in item.details.sections[s].fields.indices {
                    let field = item.details.sections[s].fields[f]
                    if let value = sampleValue(field, index: index) { item.details.sections[s].fields[f].value = value }
                }
            }
            item.details.notes = index == 0 ? "A note with **bold** text.\n\n- first\n- second" : ""
            if category == .sshKey { // a real key, so the SSH agent has something to offer
                try item.details.setSSHKey(SSHKey.generate(.ed25519, comment: email))
                item.details.sections[0].fields.append(ItemField(label: "website", kind: .url, value: "ssh://me@example.com"))
            }
            _ = try await saver.create(item)
        }

        // Watchtower cases: a reused weak password on two sites, one without HTTPS.
        for (title, url) in [("Reused One", "https://one.example.com"), ("Reused Two", "http://two.example.org")] {
            var item = VaultItem(vaultID: personal.id)
            item.overview.title = title
            item.overview.category = .login
            item.details = ItemDetails(sections: CategoryTemplates.template(for: .login))
            for s in item.details.sections.indices {
                for f in item.details.sections[s].fields.indices {
                    switch (item.details.sections[s].fields[f].purpose, item.details.sections[s].fields[f].kind) {
                    case (.username, _): item.details.sections[s].fields[f].value = email
                    case (.password, _): item.details.sections[s].fields[f].value = "password1"
                    case (_, .url): item.details.sections[s].fields[f].value = url
                    default: break
                    }
                }
            }
            _ = try await saver.create(item)
        }
    }

    /// nil leaves kinds that need a real format (dates, files, keys) empty.
    private static func sampleValue(_ field: ItemField, index: Int) -> String? {
        switch (field.purpose, field.kind) {
        case (.username, _): "sample.user\(index)"
        case (.password, _): "Sample-\(index)-Zebra-Lantern-72!"
        case (_, .url): "https://sample\(index).example.com"
        case (_, .email): email
        case (_, .otp): "JBSWY3DPEHPK3PXP"
        case (_, .text): "Sample \(field.label)"
        case (_, .concealed): "Hidden-\(index)-value"
        default: nil
        }
    }
}
#endif
