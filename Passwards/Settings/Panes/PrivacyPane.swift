import SwiftUI
import PasswardsCore
import PasswardsOrchestration

struct PrivacyPane: View {
    /// The icon setting is protected, so it can't be changed while locked.
    let isLocked: Bool
    @AppStorage(SettingsKeys.richIconsEnabled) private var showsIcons = true
    @State private var cacheCleared = false

    private static let networkChecks: [WatchtowerCheck] = [.compromisedWebsites, .vulnerablePasswords]

    var body: some View {
        SettingsSection("Watchtower checks that use the internet") {
            ForEach(Self.networkChecks) { CheckRow(check: $0) }
        }
        SettingsSection("Watchtower checks on this Mac") {
            SettingsNote("These never use the internet.")
            ForEach(WatchtowerCheck.allCases.filter { !Self.networkChecks.contains($0) }) { CheckRow(check: $0) }
        }
        SettingsSection("Website icons") {
            SettingsCheckbox(
                "Show website icons",
                note: isLocked ? "Unlock Passwards to change this." : "Each icon is downloaded from the website itself, so the site can see that someone at your internet address asked for it. No icon service learns which sites you have saved.",
                isOn: $showsIcons)
                .disabled(isLocked)
            HStack(spacing: 10) {
                Button("Delete Downloaded Icons", action: deleteIcons).buttonStyle(FlatButtonStyle())
                if cacheCleared {
                    SettingsNote(showsIcons ? "Deleted. They’re downloaded again when needed." : "Deleted.")
                }
            }
        }
        // The files show which sites are in the vault, so don't leave them behind.
        .onChange(of: showsIcons) { if showsIcons { cacheCleared = false } else { deleteIcons() } }
    }

    private func deleteIcons() {
        Task {
            await FaviconLoader.shared.clearCache()
            cacheCleared = true
            AccessibilityNotification.Announcement("Downloaded icons deleted").post()
        }
    }
}

private struct CheckRow: View {
    let check: WatchtowerCheck
    @AppStorage private var isOn: Bool

    init(check: WatchtowerCheck) {
        self.check = check
        _isOn = AppStorage(wrappedValue: true, check.settingsKey)
    }

    var body: some View { SettingsCheckbox(title, note: note, isOn: $isOn) }

    private var title: String {
        switch check {
        case .compromisedWebsites: "Compromised websites"
        case .vulnerablePasswords: "Vulnerable passwords"
        case .reusedPasswords: "Reused passwords"
        case .weakPasswords: "Weak passwords"
        case .unsecuredWebsites: "Unsecured websites"
        case .twoFactorAvailable: "Two-factor authentication"
        case .expiringItems: "Expiring items"
        case .duplicateItems: "Duplicate items"
        }
    }

    private var note: String {
        switch check {
        case .compromisedWebsites:
            "Downloads the public list of data breaches from Have I Been Pwned and compares it with your logins on this Mac. Which sites you use is never sent."
        case .vulnerablePasswords:
            "Asks Have I Been Pwned about passwords leaked in breaches. Only the first 5 characters of a scrambled form (a SHA-1 hash) of each password are sent, never the password."
        case .reusedPasswords: "The same password in more than one item."
        case .weakPasswords: "Passwords that are easy to guess."
        case .unsecuredWebsites: "Saved addresses that start with http instead of https."
        case .twoFactorAvailable: "Sites that offer one-time passwords where you haven’t saved one."
        case .expiringItems: "Cards, passports and other items about to expire."
        case .duplicateItems: "Identical copies in the same vault."
        }
    }
}
