import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// The private key of an SSH Key item: made here, or read from a file or the
/// clipboard. The key itself is never shown.
struct SSHKeyEditor: View {
    @Binding var item: VaultItem
    let fieldID: UUID
    let store: VaultStore

    @State private var isWorking = false
    @State private var problem: String?
    /// A key waiting for its passphrase.
    @State private var lockedKey: String?
    @State private var passphrase = ""
    @State private var fileOver = false
    @FocusState private var passphraseFocused: Bool
    @Environment(\.interface) private var interface

    private var isEmpty: Bool { item.details.field(fieldID)?.value.isEmpty ?? true }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if !isEmpty {
                    Text("••••••••••••").font(interface.font(14)).accessibilityLabel("Private key saved")
                    Spacer()
                }
                Menu(isEmpty ? "Add Private Key" : "Replace") {
                    Button("Generate Ed25519 (recommended)") { generate(.ed25519) }
                    ForEach([2048, 3072, 4096], id: \.self) { bits in
                        Button("Generate RSA \(String(bits))") { generate(.rsa(bits: bits)) }
                    }
                    Divider()
                    Button("Import a Key File…", action: chooseFile)
                    Button("Paste Key from Clipboard", action: paste)
                }
                .fixedSize()
                .disabled(isWorking)
                if isWorking { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                if isEmpty {
                    Text("or drop a key file here").font(interface.font(12)).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            if let lockedKey {
                HStack(spacing: 8) {
                    SecureField("Passphrase", text: $passphrase, prompt: editorPrompt("Passphrase of this key"))
                        .transferField()
                        .focused($passphraseFocused)
                        .onSubmit { read(lockedKey, passphrase: passphrase) }
                    Button("Unlock Key") { read(lockedKey, passphrase: passphrase) }
                        .buttonStyle(FlatButtonStyle(prominent: true))
                        .disabled(passphrase.isEmpty || isWorking)
                    Button("Cancel") { forgetLockedKey() }.buttonStyle(FlatButtonStyle())
                }
                .onAppear { passphraseFocused = true }
            }
            if let problem { EditorProblem(text: problem) }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .overlay { if fileOver { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accent, lineWidth: 2).padding(-4) } }
        .dropDestination(for: URL.self) { files, _ in
            guard let file = files.first, file.isFileURL, !isWorking else { return false }
            importFile(file)
            return true
        } isTargeted: { fileOver = $0 }
        .onLock(store.appState) { forgetLockedKey() }
    }

    private func forgetLockedKey() {
        lockedKey = nil
        passphrase = ""
        problem = nil
    }

    private func generate(_ type: SSHKey.NewKeyType) {
        let comment = item.overview.title
        run { try SSHKey.generate(type, comment: comment) }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true // keys are usually in ~/.ssh
        panel.message = "Choose a private key file."
        Task { if let url = await panel.choose(store.appState).first { importFile(url) } }
    }

    private func importFile(_ file: URL) {
        // A key is a few kilobytes; don't read a whole movie to find out it isn't one.
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 100_000,
              let text = try? String(contentsOf: file, encoding: .utf8) else {
            forgetLockedKey()
            problem = "This file isn’t a private key."
            return
        }
        read(text, passphrase: nil)
    }

    private func paste() {
        guard let text = ClipboardManager.board.string(forType: .string), !text.isEmpty else {
            problem = "There’s no text on the clipboard."
            return
        }
        read(text, passphrase: nil)
    }

    private func read(_ text: String, passphrase: String?) {
        run(lockedText: text) { try SSHKey.parse(text, passphrase: passphrase) }
    }

    /// Reading and making keys takes a moment, so it runs in the background, and its
    /// result only counts if this editor is still open.
    private func run(lockedText: String? = nil, _ work: @escaping @Sendable () throws -> SSHKey) {
        guard !isWorking else { return }
        isWorking = true
        EditorExtras.shared.isBusy = true
        problem = nil
        Task {
            let result = await store.appState.core.whileUnlocked { await Task.detached { Result { try work() } }.value }
            isWorking = false
            guard let result, store.editorDraft?.id == item.id else { return }
            EditorExtras.shared.isBusy = false
            do {
                try set(result.get())
                forgetLockedKey()
            } catch SSHKeyError.needsPassphrase {
                lockedKey = lockedText
            } catch SSHKeyError.wrongPassphrase {
                passphrase = ""
                problem = SSHKeyError.wrongPassphrase.localizedDescription
            } catch {
                forgetLockedKey()
                problem = error.localizedDescription
            }
        }
    }

    private func set(_ key: SSHKey) throws {
        let isMain = item.details.sections.flatMap(\.fields).first { $0.kind == .sshKey }?.id == fieldID
        if item.overview.category == .sshKey, isMain {
            try item.details.setSSHKey(key)
        } else {
            let text = try key.openSSHPrivateKey()
            item.details.updateField(fieldID) { $0.value = text }
        }
    }
}
