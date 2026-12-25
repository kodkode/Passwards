import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Takes a private SSH key out of the vault: to the clipboard or into a file, with a
/// passphrase if one is typed. The key itself is never shown.
struct ExportKeySheet: View {
    let privateKey: String
    let itemID: String
    let title: String
    let store: VaultStore

    @State private var passphrase = ""
    @State private var repeated = ""
    @State private var problem: String?
    @State private var isWorking = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.interface) private var interface

    private var isEncrypted: Bool { !passphrase.isEmpty }
    private var isReady: Bool { !isWorking && (!isEncrypted || passphrase == repeated) }
    private var kind: String { isEncrypted ? "Encrypted" : "Unencrypted" }

    var body: some View {
        TransferPage(title: "Export Private Key", close: { dismiss() }) {
            VStack(alignment: .leading, spacing: 12) {
                Text("The key is exported in the OpenSSH format, which ssh and most other programs read.")
                    .fixedSize(horizontal: false, vertical: true)
                TransferHeading("Passphrase (optional)").padding(.top, 4)
                SecureField("Passphrase", text: $passphrase, prompt: editorPrompt("Passphrase"))
                    .transferField()
                SecureField("Repeat the passphrase", text: $repeated, prompt: editorPrompt("Repeat the passphrase"))
                    .transferField()
                    .disabled(!isEncrypted)
                    .opacity(isEncrypted ? 1 : 0.5)
                if let problem {
                    EditorProblem(text: problem)
                } else if !isEncrypted {
                    TransferNote(text: "Without a passphrase, anyone who gets the exported key can use it.")
                } else if passphrase != repeated {
                    Text("Type the same passphrase twice.").foregroundStyle(.secondary)
                } else {
                    TransferNote(kind: .info, text: "The passphrase isn’t saved in Passwards. Without it, the exported key can’t be used.")
                }
            }
            .disabled(isWorking)
            .font(interface.font(13))
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        } footer: {
            if isWorking { ProgressView().controlSize(.small).accessibilityLabel("Working") }
            Button("Copy \(kind) Key", action: copy).buttonStyle(.transferSecondary).disabled(!isReady)
            Button("Save \(kind) Key…", action: save).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction).disabled(!isReady)
        }
        .frame(width: interface(460), height: interface(360))
    }

    private func copy() {
        export { key in
            ClipboardManager.copy(key, concealed: true)
            finish("\(kind) private key copied")
        }
    }

    private func save() {
        NSSavePanel.ask(name: SafeFilename.of(title), appState: store.appState) { url in
            export { key in
                do {
                    try Self.write(key, to: url)
                    finish("“\(url.lastPathComponent)” saved")
                } catch {
                    problem = "The key couldn’t be saved there. Choose another place."
                }
            }
        }
    }

    private func finish(_ message: String) {
        store.recordUse(itemID)
        store.showToast(message)
        dismiss()
    }

    /// A passphrase makes this slow on purpose, so it runs in the background. Nothing
    /// comes out of it if the vault locks meanwhile.
    private func export(_ use: @escaping (String) -> Void) {
        isWorking = true
        problem = nil
        let (privateKey, passphrase) = (privateKey, passphrase)
        Task {
            let result = await store.appState.core.whileUnlocked {
                await Task.detached { Result { try SSHKey.parse(privateKey).openSSHPrivateKey(passphrase: passphrase) } }.value
            }
            isWorking = false
            switch result {
            case .success(let key): use(key)
            case .failure(let error): problem = error.localizedDescription
            case nil: break
            }
        }
    }

    /// Readable by this user only before the key goes in, also if it replaces a file.
    static func write(_ key: String, to url: URL) throws {
        let onlyMe: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: onlyMe) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.setAttributes(onlyMe, ofItemAtPath: url.path)
        try Data(key.utf8).write(to: url)
    }
}
