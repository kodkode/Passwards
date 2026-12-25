import SwiftUI
import PasswardsCore
import PasswardsOrchestration

struct AccountPane: View {
    let appState: AppState
    @State private var sheet: AccountSheet?

    var body: some View {
        AccountPaneContent(access: appState.settingsAccess, info: info, open: { sheet = $0 }) { appState.sync.kick() }
            .accountSheet($sheet, appState: appState)
    }

    private var info: AccountPaneContent.Info? {
        guard appState.phase == .unlocked, let account = appState.account else { return nil }
        let store = appState.vaultStore
        return .init(
            name: appState.accountDisplayName, email: account.email, created: account.createdAt,
            vaults: store?.vaults.count ?? 0,
            items: store?.summaries.count { $0.trashedAt == nil } ?? 0,
            syncStatus: appState.syncStatusText, syncExplanation: appState.syncExplanation,
            syncNeedsAttention: appState.syncNeedsAttention, hasConflict: appState.sync.status == .accountConflict, isSyncOn: appState.sync.status != .disabled,
            hasRecoveryCode: appState.hasRecoveryCode)
    }
}

struct AccountPaneContent: View {
    struct Info {
        let name, email: String
        let created: Date
        let vaults, items: Int
        let syncStatus, syncExplanation: String
        let syncNeedsAttention, hasConflict, isSyncOn: Bool
        let hasRecoveryCode: Bool
    }

    let access: SettingsAccess
    let info: Info?
    let open: (AccountSheet) -> Void
    let syncNow: () -> Void

    var body: some View {
        if let info {
            header(info)
            syncState(info)
            SettingsSection("Signing in") {
                card {
                    row("Account password", "Opens Passwards on every device.", "Change…", .changePassword)
                    line
                    row("Secret Key", "Needed with your password to sign in on a new device.", "Show…", .secretKey)
                    line
                    row("Emergency Kit", "A page with your sign-in details, to print and keep safe.", "Open…", .emergencyKit)
                    line
                    row("Recovery code", info.hasRecoveryCode ? "On. Lets you back in if you forget the password." : "Off. If you forget the password, nobody can let you back in.",
                        info.hasRecoveryCode ? "Manage…" : "Set Up…", .recoveryCode)
                }
            }
            SettingsSection("Devices") {
                card {
                    row("Another Mac or iPhone", "Shows a code and your Secret Key for one minute.", "Set Up…", .setUpDevice)
                    line
                    row("This Mac", "Removes your vault from this Mac. iCloud keeps its copy.", "Sign Out…", .signOut)
                }
            }
        } else if access == .noAccount {
            SettingsNote("There’s no account on this Mac yet. Set one up in the main window.")
        } else {
            SettingsLockedNote(text: "Unlock Passwards to see your account.")
        }
    }

    private func header(_ info: Info) -> some View {
        HStack(spacing: 16) {
            DefaultAvatarView(size: 62).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(info.name).font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(info.email).font(.system(size: 13)).foregroundStyle(.secondary)
                SettingsNote("Since \(info.created.formatted(date: .long, time: .omitted)) · \(count(info.vaults, "vault")) · \(count(info.items, "item"))")
            }
            .lineLimit(1)
        }
    }

    private func syncState(_ info: Info) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: info.syncNeedsAttention ? "exclamationmark.icloud.fill" : info.isSyncOn ? "checkmark.icloud.fill" : "icloud.slash.fill")
                .foregroundStyle(info.syncNeedsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("iCloud sync: \(info.syncStatus)").font(.system(size: 13, weight: .medium))
                SettingsNote(info.syncExplanation)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if info.hasConflict {
                Button("Replace…") { open(.replaceCloud) }
                    .buttonStyle(FlatButtonStyle())
                    .accessibilityLabel("Replace the account in iCloud")
            } else if info.isSyncOn { Button("Sync Now", action: syncNow).buttonStyle(FlatButtonStyle()) }
        }
        .padding(12)
        .transferCard()
    }

    private var line: some View { Theme.fieldCardBorder.frame(height: 1) }

    private func card(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 0, content: rows).transferCard()
    }

    private func row(_ title: String, _ detail: String, _ button: String, _ sheet: AccountSheet) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                SettingsNote(detail)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button(button) { open(sheet) }
                .buttonStyle(FlatButtonStyle())
                .accessibilityLabel("\(button.replacingOccurrences(of: "…", with: "")): \(title)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func count(_ number: Int, _ unit: String) -> String { "\(number) \(unit)\(number == 1 ? "" : "s")" }
}
