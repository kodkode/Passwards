import SwiftUI
import PasswardsOrchestration
import PasswardsCore

/// Credentials + confirmation for restoring an encrypted backup. Reused by both
/// Settings (replace the current vault) and onboarding (fresh Mac). The
/// "replaces everything" warning only shows when an account already exists.
struct RestoreBackupSheet: View {
    let appState: AppState
    let fileData: Data
    let header: BackupFile
    @Environment(\.dismiss) private var dismiss

    @State private var useRecoveryCode = false
    @State private var password = ""
    @State private var secretKey = ""
    @State private var recoveryCode = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var newScore: PasswordStrength.Score { PasswordStrength.score(newPassword) }

    private var formValid: Bool {
        if useRecoveryCode {
            return !recoveryCode.isEmpty && newPassword.count >= 10 && newPassword == confirmPassword
        }
        return !password.isEmpty && !secretKey.isEmpty
    }

    var body: some View {
        TransferPage(title: "Restore from Backup", close: isWorking ? nil : { dismiss() }) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Backup of \(header.account.email), made \(header.createdAt.formatted(date: .long, time: .shortened)).")
                if appState.account != nil {
                    TransferNote(text: "This replaces everything in Passwards on this Mac. Items that are in neither the backup nor iCloud are lost.")
                }

                if useRecoveryCode {
                    labeled("Recovery code") {
                        TextField("Recovery code", text: $recoveryCode, prompt: Text("RC-XXXXX-XXXXX-XXXXX-XXXXX-XXXXX-XXXXX"))
                            .transferField().font(.system(size: 13, design: .monospaced))
                    }
                    labeled("New account password") {
                        SecureField("New account password", text: $newPassword, prompt: Text("At least 10 characters")).transferField()
                        if !newPassword.isEmpty { StrengthBar(score: newScore) }
                        SecureField("Repeat new password", text: $confirmPassword, prompt: Text("Repeat the new password")).transferField()
                        if !confirmPassword.isEmpty, confirmPassword != newPassword {
                            Text("The passwords don’t match.").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    labeled("Account password") {
                        SecureField("Account password", text: $password, prompt: Text("The one you used when the backup was made")).transferField()
                    }
                    labeled("Secret Key") {
                        TextField("Secret Key", text: $secretKey, prompt: Text("A3-XXXXXX-XXXXXX-XXXXX-XXXXX-XXXXX-XXXXX"))
                            .transferField().font(.system(size: 13, design: .monospaced))
                    }
                }

                Button(useRecoveryCode ? "Use the account password and Secret Key instead" : "Use a recovery code instead") {
                    useRecoveryCode.toggle()
                    errorMessage = nil
                }
                .buttonStyle(.link)

                if let errorMessage { TransferNote(kind: .error, text: errorMessage) }
            }
            .font(.system(size: 13))
            .disabled(isWorking)
            .padding(.horizontal, 24)
            .padding(.top, 4)
            .padding(.bottom, 18)
        } footer: {
            if isWorking {
                ProgressView().controlSize(.small)
                Text("Restoring…").font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                Button("Cancel") { dismiss() }.buttonStyle(.transferSecondary)
                Button("Restore", action: restore)
                    .buttonStyle(.transferPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!formValid)
            }
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(isWorking)
        .onLock(appState) {
            password = ""
            secretKey = ""
            recoveryCode = ""
            newPassword = ""
            confirmPassword = ""
            dismiss()
        }
    }

    private func labeled(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            TransferHeading(title)
            content()
        }
    }

    private func restore() {
        errorMessage = nil
        if useRecoveryCode, newScore < .fair {
            errorMessage = "That password is too weak to protect a vault. Add more words or characters."
            return
        }
        isWorking = true
        Task {
            do {
                if useRecoveryCode {
                    try await appState.restoreBackup(fileData: fileData, recoveryCode: recoveryCode.trimmingCharacters(in: .whitespacesAndNewlines), newPassword: newPassword)
                } else {
                    try await appState.restoreBackup(fileData: fileData, password: password, typedSecretKey: secretKey)
                }
                dismiss()
            } catch AppState.BackupRestoreError.wrongCredentials {
                errorMessage = useRecoveryCode
                    ? "That recovery code didn’t work. Check it and try again."
                    : "The password or Secret Key is wrong. Check both and try again."
            } catch {
                errorMessage = "Restore failed: \(error.localizedDescription)"
            }
            isWorking = false
        }
    }
}
