import AppKit
import SwiftUI

/// Shown when opening the on-disk vault fails (corruption, a locked file, a
/// transient disk error, or a failed migration). Deliberately offers NO
/// "create a new account" path: routing a recoverable open failure into
/// onboarding would let a fresh account overwrite the existing vault's key
/// material and orphan every stored item. The vault on disk is untouched —
/// the user can retry, restore from a backup, or quit and investigate.
struct DatabaseErrorView: View {
    let appState: AppState

    @State private var isRetrying = false
    @State private var restoreChoice: Backup.Chosen?
    @State private var showEraseConfirm = false

    /// Restoring writes into the database, so it needs one that opened.
    private var canRestore: Bool { appState.database != nil }

    var body: some View {
        SplitScreen {
            OnboardingPage(
                title: "Your vault couldn’t be opened",
                text: "It’s still on this Mac, encrypted, and nothing in it was changed. Often this passes: another copy of Passwards may be open, or the disk may be full."
            ) {
                if let detail = appState.bootstrapError {
                    Text(detail)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transferCard()
                }
                if appState.resetFailed { TransferNote(kind: .error, text: ResetSheet.failure) }
            } buttons: {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 10) {
                        Button("Try Again") {
                            isRetrying = true
                            Task {
                                await appState.retryOpeningVault()
                                isRetrying = false
                            }
                        }
                        .buttonStyle(.transferPrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isRetrying)
                        Button("Restore from Backup…") {
                            Task { if let chosen = await Backup.chooseBackupFile() { restoreChoice = chosen } }
                        }
                        .buttonStyle(.transferSecondary)
                        .disabled(!canRestore || isRetrying)
                        Button("Quit") { AppDelegate.quit() }.buttonStyle(.transferSecondary)
                    }
                    if !canRestore {
                        Text("Restoring is off because it needs a vault that opens. If trying again doesn’t help and you have a backup file, erase first. You can restore it on the next screen.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Last resort, kept apart and behind a typed confirmation.
                    Button("Erase and Start Over…") { showEraseConfirm = true }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
            }
            .frame(width: 380)
        }
        .sheet(item: $restoreChoice) { RestoreBackupSheet(appState: appState, fileData: $0.data, header: $0.file) }
        .sheet(isPresented: $showEraseConfirm) {
            ResetSheet(appState: appState, backupAdvice: canRestore
                ? "If you have a backup file, cancel and restore it instead."
                : "If you have a backup file, erase first, then choose “Restore from a Backup File…” on the next screen."
            ) { showEraseConfirm = false }
        }
    }
}
