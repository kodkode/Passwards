import SwiftUI
import PasswardsCore
import PasswardsOrchestration

enum ApprovalAnswer: Equatable {
    case approved
    /// Cancelled, or locked meanwhile.
    case dismissed
    case problem(String)

    static let wrongPassword = problem("That isn’t the account password.")
}

/// Asks for the account password, or Touch ID, before a secret is shown.
struct AccountApproval: View {
    let title: String
    let text: String
    let canUseTouchID: Bool
    let checkPassword: (String) async -> ApprovalAnswer
    let checkTouchID: () async -> ApprovalAnswer
    let approved: () -> Void
    let close: () -> Void

    @State private var password: String
    @State private var problem: String?
    @State private var isWorking = false
    @FocusState private var focused: Bool

    /// With `touchIDReason` nil only the password will do.
    init(_ title: String, text: String, touchIDReason: String?, appState: AppState, approved: @escaping () -> Void, close: @escaping () -> Void) {
        self.init(
            title, text: text, canUseTouchID: touchIDReason != nil && appState.biometricUnlockAllowed,
            checkPassword: { password in
                switch await appState.core.whileUnlocked({ await appState.verifyAccountPassword(password) }) {
                case nil: return .dismissed
                case true?: return .approved
                case false?:
                    // Without the Secret Key every password looks wrong.
                    guard let id = appState.account?.id, KeychainStore.loadSecretKey(accountID: id) == nil else { return .wrongPassword }
                    return .problem(SecretKeyPage.missing)
                }
            },
            checkTouchID: {
                switch await appState.core.whileUnlocked({ await BiometricUnlock.unlock(reason: touchIDReason ?? "") }) {
                case nil, .userCancelled?: .dismissed
                case .success?: .approved
                case .lockedOut?: .problem("Touch ID is blocked after too many tries. Type your account password instead.")
                case .invalidated?: .problem("The fingerprints on this Mac have changed. Type your account password instead.")
                default: .problem("Touch ID didn’t work. Type your account password instead.")
                }
            },
            approved: approved, close: close)
    }

    init(_ title: String, text: String, canUseTouchID: Bool, password: String = "", problem: String? = nil,
         checkPassword: @escaping (String) async -> ApprovalAnswer, checkTouchID: @escaping () async -> ApprovalAnswer,
         approved: @escaping () -> Void, close: @escaping () -> Void) {
        self.title = title
        self.text = text
        self.canUseTouchID = canUseTouchID
        self.checkPassword = checkPassword
        self.checkTouchID = checkTouchID
        self.approved = approved
        self.close = close
        _password = State(initialValue: password)
        _problem = State(initialValue: problem)
    }

    var body: some View {
        TransferPage(title: title, close: close) {
            VStack(alignment: .leading, spacing: 14) {
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                AccountPasswordField("Account password", text: $password, submit: submit).focused($focused)
                if let problem { TransferNote(kind: .error, text: problem) }
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
        } footer: {
            if canUseTouchID {
                Button { touchID() } label: { Label("Use Touch ID", systemImage: "touchid") }
                    .buttonStyle(.transferSecondary)
            }
            WorkingButton("Continue", isWorking: isWorking, action: submit)
                .disabled(password.isEmpty || isWorking)
        }
        .onAppear { focused = true }
        .onChange(of: password) { if !isWorking { problem = nil } }
        .onDisappear { password = "" }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        check { await checkPassword(password) }
    }

    private func touchID() { check(checkTouchID) }

    private func check(_ answer: @escaping () async -> ApprovalAnswer) {
        guard !isWorking else { return }
        isWorking = true
        problem = nil
        Task {
            let answer = await answer()
            isWorking = false
            switch answer {
            case .approved:
                password = ""
                approved()
            case .problem(let text): problem = text
            case .dismissed: break
            }
        }
    }
}

/// Why an account change failed, in words for the user.
func accountProblem(_ error: any Error) -> String {
    switch error {
    case AccountController.UnlockError.missingSecretKey: SecretKeyPage.missing
    case AccountController.PasswordChangeError.notUnlocked, AccountController.RecoveryError.notUnlocked: "Passwards was locked. Unlock it and try again."
    default: error.localizedDescription
    }
}

struct AccountPasswordField: View {
    let label: String
    @Binding var text: String
    var submit: () -> Void = {}

    init(_ label: String, text: Binding<String>, submit: @escaping () -> Void = {}) {
        self.label = label
        _text = text
        self.submit = submit
    }

    var body: some View {
        SecureField(label, text: $text, prompt: Text(label))
            .labelsHidden()
            .transferField()
            .onSubmit(submit)
            .accessibilityLabel(label)
    }
}

/// A dialog's main button, which shows that it's busy.
struct WorkingButton: View {
    let title: String
    let isWorking: Bool
    let action: () -> Void

    init(_ title: String, isWorking: Bool, action: @escaping () -> Void) {
        self.title = title
        self.isWorking = isWorking
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .opacity(isWorking ? 0 : 1)
                .overlay { if isWorking { ProgressView().controlSize(.small) } }
        }
        .buttonStyle(.transferPrimary)
        .keyboardShortcut(.defaultAction)
        .accessibilityLabel(title)
    }
}

/// A secret in large letters with a button to copy it. Not selectable on purpose:
/// a manual copy would skip the clipboard's protection.
struct SecretBox: View {
    let label: String
    let value: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.fieldLabel)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: value)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(label)
                    .accessibilityValue(value)
                Spacer(minLength: 0)
                Button {
                    ClipboardManager.copy(value, concealed: true)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(FlatButtonStyle())
                .accessibilityLabel(copied ? "Copied" : "Copy \(label)")
            }
        }
        .padding(13)
        .transferCard()
        .task(id: copied) {
            guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            copied = false
        }
    }
}
