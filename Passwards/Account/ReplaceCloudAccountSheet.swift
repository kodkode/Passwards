import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Replaces another Passwards account in iCloud with the one on this Mac, after approval
/// and a typed word. Shows which account goes, and only that one is ever replaced.
struct ReplaceCloudAccountSheet: View {
    let appState: AppState
    let close: () -> Void
    @State private var isApproved = false
    @State private var old: OtherCloudAccount?
    @State private var isWorking = false
    @State private var isDone = false
    @State private var problem: String?

    var body: some View {
        Group {
            if isApproved {
                ReplaceCloudAccountPage(
                    old: old, newEmail: appState.account?.email ?? "", items: itemCount,
                    isWorking: isWorking, isDone: isDone, problem: problem,
                    backUp: {
                        close()
                        // Its own dialog can't open over this one.
                        Task {
                            try? await Task.sleep(for: .milliseconds(400))
                            Backup.saveBackup(appState: appState)
                        }
                    },
                    retry: { Task { await look() } }, replace: replace, close: close)
                .task { await look() }
            } else {
                AccountApproval(
                    "Replace the Account in iCloud",
                    text: "iCloud has another Passwards account. You can delete it there and use the vault on this Mac instead. First show that it’s you.",
                    touchIDReason: "replace the account in iCloud", appState: appState,
                    approved: { isApproved = true }, close: close)
                .frame(width: 500, height: 280)
            }
        }
        .onLock(appState) { close() } // what was started goes on, and is safe while locked
    }

    private var itemCount: Int { appState.vaultStore?.summaries.count { $0.trashedAt == nil } ?? 0 }

    private func look() async {
        problem = nil
        do {
            old = try await appState.sync.otherCloudAccount()
            if old == nil { problem = "iCloud no longer has another account. Turn Sync with iCloud off and on again in Settings > Advanced." }
        } catch {
            problem = Self.text(error as? SyncController.LookupError ?? .init(error)) + " Nothing was changed."
        }
    }

    private func replace() {
        guard !isWorking, let old else { return }
        isWorking = true
        problem = nil
        Task {
            do {
                switch try await appState.sync.replaceCloudAccount(old.id) {
                case .replaced: isDone = true
                case .changedMeanwhile:
                    self.old = nil
                    problem = "The account in iCloud has changed meanwhile, so nothing was deleted. Look again before you decide."
                case .notNeeded:
                    problem = "Nothing was changed. Close this and look at the iCloud status in Settings > Account."
                }
            } catch let failure as SyncController.ReplacementFailure {
                problem = Self.text(failure.reason) + (failure.hasBegun
                    ? " It may not be finished. Try again; if iCloud already has this Mac’s account, the next sync finishes it too."
                    : " Nothing was changed.")
            } catch {
                problem = error.localizedDescription
            }
            isWorking = false
        }
    }

    private static func text(_ error: SyncController.LookupError) -> String {
        switch error {
        case .offline: "iCloud can’t be reached. Check your internet connection."
        case .notSignedIn: "This Mac isn’t signed in to iCloud. Sign in in System Settings."
        case .other(let message): message
        }
    }
}

struct ReplaceCloudAccountPage: View {
    /// nil until it's known.
    let old: OtherCloudAccount?
    let newEmail: String
    let items: Int
    let isWorking, isDone: Bool
    let problem: String?
    let backUp, retry, replace, close: () -> Void
    @State private var typed = ""

    private static let word = "REPLACE"
    private var isConfirmed: Bool { typed.trimmingCharacters(in: .whitespaces) == Self.word }

    var body: some View {
        TransferPage(title: "Replace the Account in iCloud", close: isWorking ? nil : close) {
            VStack(alignment: .leading, spacing: 14) {
                if isDone {
                    text("The other account is gone from iCloud. The vault on this Mac is now being uploaded; Settings > Account shows when it’s up to date.")
                    text("If another Mac still uses the old account, sign out there. On an iPhone, delete the app and install it again. Then sign in with \(newEmail).")
                } else {
                    if let old {
                        TransferNote(kind: .error, text: "This deletes the other account and all its items from iCloud. It can’t be undone.")
                        VStack(alignment: .leading, spacing: 8) {
                            account("Deleted from iCloud", old.email, Self.detail(old))
                            account("Uploaded instead", newEmail, "The vault on this Mac · \(Self.count(items))")
                        }
                        text("Save a backup of the vault on this Mac first, if you haven’t.")
                        Button("Save Encrypted Backup…", action: backUp).buttonStyle(FlatButtonStyle()).disabled(isWorking)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Type \(Self.word) to confirm").font(.system(size: 12.5, weight: .medium)).accessibilityHidden(true)
                            TextField("Type \(Self.word) to confirm", text: $typed, prompt: Text(verbatim: ""))
                                .labelsHidden()
                                .autocorrectionDisabled()
                                .transferField()
                                .disabled(isWorking)
                                .accessibilityLabel("Type \(Self.word) to confirm")
                        }
                    } else if problem == nil {
                        ProgressView().controlSize(.small).accessibilityLabel("Looking up the account in iCloud")
                    }
                    if let problem { TransferNote(kind: .error, text: problem) }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .padding(.bottom, 20)
        } footer: {
            if isDone {
                Button("Done", action: close).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", action: close).buttonStyle(.transferSecondary).disabled(isWorking)
                if old == nil {
                    Button("Try Again", action: retry).buttonStyle(.transferPrimary).disabled(problem == nil)
                } else {
                    DestructiveButton("Replace Account", isWorking: isWorking, action: replace).disabled(!isConfirmed || isWorking)
                }
            }
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func count(_ items: Int) -> String { "\(items) item\(items == 1 ? "" : "s")" }

    /// Both accounts can have the same email address, so also what tells them apart.
    private static func detail(_ old: OtherCloudAccount) -> String {
        "The other account · \(count(old.items))" + (old.lastChange.map { " · last changed \($0.formatted(date: .long, time: .omitted))" } ?? "")
    }

    private func text(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
    }

    private func account(_ title: String, _ email: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.fieldLabel)
            Text(verbatim: email).font(.system(size: 13, weight: .medium))
            SettingsNote(detail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .transferCard()
        .accessibilityElement(children: .combine)
    }
}
