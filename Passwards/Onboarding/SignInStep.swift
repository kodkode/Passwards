import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// Finds the account in iCloud first, so a missing connection or account is said
/// before anything has been typed.
struct SignInStep: View {
    let appState: AppState
    let back: () -> Void
    let recover: () -> Void

    private enum Search {
        case running
        case found(AccountCrypto.AccountKeyRecord)
        case failed(String)
    }

    @State private var search = Search.running
    @State private var attempt = 0
    @State private var password = ""
    @State private var secretKey = ""
    /// This Mac's Keychain still has the account's Secret Key, from a vault that was
    /// here before. It is used without being shown.
    @State private var usesSavedKey = false
    @State private var isWorking = false
    @State private var error: String?
    @FocusState private var passwordFocused: Bool

    var body: some View {
        OnboardingPage(title: "Sign in", text: "Your vault is downloaded from iCloud and opened with your account password and your Secret Key.", error: error) {
            switch search {
            case .running:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Looking for your account in iCloud…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            case .failed(let message):
                TransferNote(kind: .error, text: message)
            case .found(let account):
                HStack(spacing: 12) {
                    DefaultAvatarView(size: 36).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.email).font(.system(size: 13, weight: .semibold))
                        Text("Found in iCloud").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .transferCard()
                .accessibilityElement(children: .combine)
                VStack(alignment: .leading, spacing: 6) {
                    TransferHeading("Account password")
                    SecureField("Account password", text: $password).transferField().focused($passwordFocused)
                        .onAppear { passwordFocused = true }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TransferHeading("Secret Key")
                        Spacer()
                        Group {
                            if usesSavedKey {
                                Button("Type It Instead") { usesSavedKey = false }
                            } else {
                                Button("Read from Emergency Kit…", action: readKit)
                                    .help("Choose the saved PDF, or a photo or scan of it")
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.link)
                        .disabled(isWorking)
                    }
                    if !usesSavedKey {
                        TextField("Secret Key", text: $secretKey, prompt: .hint("A3-XXXXXX-XXXXXX-XXXXX-XXXXX-XXXXX-XXXXX"))
                            .transferField()
                            .font(.system(size: 12, design: .monospaced))
                    }
                    Text(usesSavedKey
                         ? "It’s saved on this Mac from before, so you don’t have to type it."
                         : "It’s in your Emergency Kit, and in Settings on a device that already uses Passwards.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if account.recoveryEnabled {
                    Button("Use a recovery code instead", action: recover)
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.link)
                }
            }
        } buttons: {
            Button("Back", action: back).buttonStyle(.transferSecondary).disabled(isWorking)
            switch search {
            case .running: EmptyView()
            case .failed: Button("Try Again") { attempt += 1 }.buttonStyle(.transferPrimary)
            case .found(let account):
                Button("Sign In") { signIn(account) }
                    .buttonStyle(.transferPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || (secretKey.isEmpty && !usesSavedKey) || isWorking)
                if isWorking { ProgressView().controlSize(.small) }
            }
        }
        .task(id: attempt) { await findAccount() }
    }

    private func findAccount() async {
        search = .running
        do {
            guard let account = try await appState.core.findCloudAccount() else {
                return search = .failed("There’s no Passwards account in this iCloud account. Go back to create one, or check which iCloud account this Mac uses.")
            }
            usesSavedKey = secretKey.isEmpty && KeychainStore.loadSecretKey(accountID: account.accountID) != nil
            search = .found(account)
        } catch {
            search = .failed(UnlockMessage.setupFailure(error))
        }
    }

    private func readKit() {
        Task {
            guard let file = await EmergencyKitReader.chooseFile() else { return }
            isWorking = true
            error = nil
            if let key = await EmergencyKitReader.secretKey(in: file) {
                secretKey = key.formatted
            } else {
                error = "No Secret Key was found in that file. Type it in from your Emergency Kit instead."
            }
            isWorking = false
        }
    }

    private func signIn(_ account: AccountCrypto.AccountKeyRecord) {
        let key = usesSavedKey ? KeychainStore.loadSecretKey(accountID: account.accountID)?.formatted ?? "" : secretKey
        isWorking = true
        error = nil
        Task {
            do {
                try await appState.signInToExistingAccount(remote: account, password: password, typedSecretKey: key)
            } catch {
                self.error = UnlockMessage.setupFailure(error)
            }
            isWorking = false
        }
    }
}
