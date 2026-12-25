import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// Recover access on this Mac when the password is forgotten. On success the app
/// unlocks and the lock screen, with this sheet, is gone.
struct RecoverWithCodeSheet: View {
    let appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var form = RecoveryForm.Input()
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        TransferPage(title: "Use Your Recovery Code", close: isWorking ? nil : { dismiss() }) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Your recovery code opens the vault without the old password. Choose a new password for it; your items and your Secret Key stay the same.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                RecoveryForm(input: $form)
                if let error { TransferNote(kind: .error, text: error) }
            }
            .padding(20)
        } footer: {
            if isWorking { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }.buttonStyle(.transferSecondary).disabled(isWorking)
            Button("Set New Password", action: recover)
                .buttonStyle(.transferPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!form.isComplete || isWorking)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func recover() {
        error = form.problem
        guard error == nil else { return }
        isWorking = true
        Task {
            do {
                try await appState.recoverWithCode(form.trimmedCode, newPassword: form.password)
                dismiss()
            } catch {
                self.error = UnlockMessage.setupFailure(error)
            }
            isWorking = false
        }
    }
}

/// Recovery code and new password, here and when setting up a Mac.
struct RecoveryForm: View {
    struct Input {
        var code = ""
        var password = ""
        var repeated = ""

        /// Pasted text often ends with a line break.
        var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

        var isComplete: Bool { !code.isEmpty && password.count >= 10 && password == repeated }

        /// What is wrong with it before anything is tried.
        var problem: String? {
            if RecoveryCode(parsing: trimmedCode) == nil {
                return "That isn’t a complete recovery code. It starts with RC and has 32 letters and numbers."
            }
            return NewPasswordFields.problem(password)
        }
    }

    @Binding var input: Input

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                TransferHeading("Recovery code")
                TextField("Recovery code", text: $input.code, prompt: .hint("RC-XXXXX-XXXXX-XXXXX-XXXXX-XXXXX-XXXXX"))
                    .transferField()
                    .font(.system(size: 12.5, design: .monospaced))
            }
            NewPasswordFields(title: "New account password", password: $input.password, repeated: $input.repeated)
        }
    }
}

/// A new account password, typed twice.
struct NewPasswordFields: View {
    let title: String
    @Binding var password: String
    @Binding var repeated: String

    static func problem(_ password: String) -> String? {
        PasswordStrength.score(password) >= .fair ? nil : "That password is too easy to guess. Add a few more words or characters."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TransferHeading(title)
            SecureField("At least 10 characters", text: $password).transferField().accessibilityLabel(title)
            if !password.isEmpty { StrengthBar(score: PasswordStrength.score(password)) }
            SecureField("Type it again", text: $repeated).transferField().accessibilityLabel("Repeat password")
            if !repeated.isEmpty, repeated != password, !password.hasPrefix(repeated) {
                Text("The passwords don’t match.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
}
