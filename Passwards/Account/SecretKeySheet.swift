import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Shows the Secret Key after the account password.
struct SecretKeySheet: View {
    let appState: AppState
    let close: () -> Void
    @State private var key: SecretKey?

    var body: some View {
        Group {
            if let key {
                SecretKeyPage(secretKey: key.formatted, close: close)
            } else {
                AccountApproval(
                    "Secret Key", text: "Enter your account password to see your Secret Key.", touchIDReason: nil,
                    appState: appState, approved: reveal, close: close)
            }
        }
        .frame(width: 480, height: 300)
        .onLock(appState) {
            key = nil
            close()
        }
    }

    private func reveal() {
        guard appState.phase == .unlocked, let account = appState.account else { return }
        key = KeychainStore.loadSecretKey(accountID: account.id)
    }
}

struct SecretKeyPage: View {
    static let missing = "The Secret Key isn’t in this Mac’s Keychain. Look for it in your Emergency Kit or on another device."

    let secretKey: String
    let close: () -> Void

    var body: some View {
        TransferPage(title: "Secret Key", close: close) {
            VStack(alignment: .leading, spacing: 14) {
                Text("You need it, together with your password, to sign in on a new device. Passwards made it for you and nobody else has it.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                SecretBox(label: "Secret Key", value: secretKey)
                SettingsNote("The Emergency Kit is a page with this key on it, made to be printed.")
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
        } footer: {
            Button("Done", action: close).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
    }
}
