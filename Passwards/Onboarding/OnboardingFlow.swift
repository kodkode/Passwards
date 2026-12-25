import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// Setting up Passwards on this Mac: create an account, sign in to the one in
/// iCloud, use a recovery code, or restore a backup. Each ends with the vault
/// unlocked, where the main window goes on with Touch ID and the first steps.
struct OnboardingFlow: View {
    let appState: AppState

    enum Step { case welcome, create, signIn, recover }

    @State var step = Step.welcome
    @State private var restoreChoice: Backup.Chosen?

    var body: some View {
        SplitScreen {
            Group {
                if let account = appState.newAccount {
                    EmergencyKitStep(account: account, finish: appState.finishOnboarding)
                } else {
                    page
                }
            }
            .frame(width: 360)
        }
        .sheet(item: $restoreChoice) { RestoreBackupSheet(appState: appState, fileData: $0.data, header: $0.file) }
    }

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome:
            WelcomeStep(offersCloud: appState.canUseCloudAccount, go: { step = $0 }) {
                Task { if let chosen = await Backup.chooseBackupFile() { restoreChoice = chosen } }
            }
        case .create:
            CreateAccountStep(appState: appState, back: { step = .welcome }, signIn: { step = .signIn })
        case .signIn:
            SignInStep(appState: appState, back: { step = .welcome }, recover: { step = .recover })
        case .recover:
            RecoverStep(appState: appState) { step = .welcome }
        }
    }
}

/// The frame of a step: which one it is, title, explanation, content, buttons.
struct OnboardingPage<Content: View, Buttons: View>: View {
    var progress: String?
    let title: String
    let text: String
    var error: String?
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                if let progress { Text(progress).font(.system(size: 12)).foregroundStyle(.secondary) }
                Text(title).font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
            if let error { TransferNote(kind: .error, text: error).id(error) }
            HStack(spacing: 10) { buttons }
        }
    }
}

private struct WelcomeStep: View {
    let offersCloud: Bool
    let go: (OnboardingFlow.Step) -> Void
    let restore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to Passwards").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Your passwords, cards and notes, encrypted on this Mac so that only you can read them.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 10) {
                Button { go(.create) } label: { Text("Create Your Account").frame(maxWidth: .infinity) }
                    .buttonStyle(.transferPrimary)
                    .keyboardShortcut(.defaultAction)
                if offersCloud {
                    Button { go(.signIn) } label: { Text("Sign In to an Existing Account").frame(maxWidth: .infinity) }
                        .buttonStyle(.transferSecondary)
                }
            }
            .frame(width: 280)
            VStack(alignment: .leading, spacing: 9) {
                Text("Already used Passwards before?").font(.system(size: 12)).foregroundStyle(.secondary)
                Group {
                    Button("Restore from a Backup File…", action: restore)
                    if offersCloud { Button("Use a Recovery Code") { go(.recover) } }
                }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Theme.link)
            }
        }
    }
}

private struct CreateAccountStep: View {
    let appState: AppState
    let back: () -> Void
    let signIn: () -> Void

    @State private var email = ""
    @State private var password = ""
    @State private var repeated = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var cloudAccountFound = false
    @FocusState private var emailFocused: Bool

    private var isComplete: Bool { email.contains("@") && password.count >= 10 && password == repeated }

    var body: some View {
        OnboardingPage(
            progress: "Step 1 of 2", title: "Create your account",
            text: "The account password opens your vault. Make it long and easy for you to remember: nobody can look it up or reset it for you.",
            error: error
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    TransferHeading("Email")
                    TextField("Email", text: $email, prompt: .hint("you@example.com")).transferField().focused($emailFocused)
                    Text("Only a name for your account. Nothing is sent to it.").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                NewPasswordFields(title: "Account password", password: $password, repeated: $repeated)
            }
        } buttons: {
            Button("Back", action: back).buttonStyle(.transferSecondary).disabled(isWorking)
            Button("Continue") { create() }
                .buttonStyle(.transferPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!isComplete || isWorking)
            if isWorking { ProgressView().controlSize(.small) }
        }
        .task { emailFocused = true }
        .alert("You already have an account", isPresented: $cloudAccountFound) {
            Button("Sign In", action: signIn)
            Button("Create Separate Account", role: .destructive) { create(allowingSeparateAccount: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This iCloud account already has a Passwards vault. Sign in to use it here. If you create a separate account instead, it stays on this Mac and won’t sync.")
        }
    }

    private func create(allowingSeparateAccount: Bool = false) {
        error = NewPasswordFields.problem(password)
        guard error == nil else { return }
        isWorking = true
        Task {
            do {
                // The Emergency Kit comes next by itself.
                _ = try await appState.createAccount(email: email, password: password, allowingSeparateAccount: allowingSeparateAccount)
            } catch AccountController.CreateAccountError.accountExistsInICloud {
                cloudAccountFound = true
            } catch {
                self.error = "The account couldn’t be created: \(error.localizedDescription)"
            }
            isWorking = false
        }
    }
}

struct EmergencyKitStep: View {
    let account: AppState.OnboardingResult
    let finish: () -> Void
    @State private var isSaved = false

    var body: some View {
        OnboardingPage(
            progress: "Step 2 of 2", title: "Save your Emergency Kit",
            text: "Passwards made a Secret Key for you. Together with your password it protects your vault, and you need both on a new device. The Emergency Kit is a page with the key and room for your password. Print it and keep it somewhere safe."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    TransferHeading("Secret Key")
                    Text(account.secretKey.formatted)
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .transferCard()
                }
                HStack(spacing: 10) {
                    Button("Save Emergency Kit…") {
                        EmergencyKitPDF.save(email: account.email, secretKey: account.secretKey, presentingWindow: NSApp.keyWindow)
                    }
                    Button("Copy Key") { ClipboardManager.copy(account.secretKey.formatted, concealed: true) }
                }
                .buttonStyle(.transferSecondary)
                Toggle("I’ve kept my Secret Key somewhere safe", isOn: $isSaved).toggleStyle(.checkbox).font(.system(size: 13))
            }
        } buttons: {
            Button("Open Passwards", action: finish)
                .buttonStyle(.transferPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!isSaved)
        }
    }
}

private struct RecoverStep: View {
    let appState: AppState
    let back: () -> Void
    @State private var form = RecoveryForm.Input()
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        OnboardingPage(
            title: "Use your recovery code",
            text: "Your vault is downloaded from iCloud and opened with the code. Choose a new account password for it. The Secret Key comes back by itself.",
            error: error
        ) {
            RecoveryForm(input: $form)
        } buttons: {
            Button("Back", action: back).buttonStyle(.transferSecondary).disabled(isWorking)
            Button("Recover", action: recover)
                .buttonStyle(.transferPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!form.isComplete || isWorking)
            if isWorking { ProgressView().controlSize(.small) }
        }
    }

    private func recover() {
        error = form.problem
        guard error == nil else { return }
        isWorking = true
        Task {
            do { try await appState.recoverWithCode(form.trimmedCode, newPassword: form.password) } catch { self.error = UnlockMessage.setupFailure(error) }
            isWorking = false
        }
    }
}
