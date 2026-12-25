import PasswardsCore
import SwiftUI
import UniformTypeIdentifiers

/// Sets up one-time passwords from a key, an otpauth link, or a QR code in a picture.
/// Says at once if a key can't work, and shows the current code if it does.
struct OneTimePasswordEditor: View {
    @Binding var value: String
    let name: String
    let appState: AppState
    let isCurrent: () -> Bool
    let focus: EditorFocusBinding
    let fieldID: UUID

    @State private var revealed = false
    @State private var pictureProblem: OneTimePasswordSetup.Problem?
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                SecretField(name: name, prompt: "Setup key or otpauth:// link", text: $value, revealed: $revealed, focus: focus, fieldID: fieldID)
                Menu {
                    Button("Choose a Picture of a QR Code…", action: choosePicture)
                    Button("Use the QR Code on the Clipboard", action: useClipboard)
                } label: {
                    EditorIconLabel(systemName: "qrcode", tint: Theme.accent)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Read a QR Code")
                .accessibilityLabel("Read a QR code")
            }
            if let problem {
                EditorProblem(text: problem.localizedDescription)
            } else if !value.isEmpty, OneTimePasswordSetup.problem(with: value) == nil, let generator = TOTPGenerator(userInput: value) {
                TimelineView(.periodic(from: .now, by: 1)) { time in
                    Text("Works. The code is now \(Self.spaced(generator.code(at: time.date)))")
                        .font(interface.font(12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: value) { pictureProblem = nil }
        .dropDestination(for: URL.self) { files, _ in
            guard let file = files.first, file.isFileURL else { return false } // not a web address, which would be fetched
            read { Self.data(in: file) }
            return true
        }
    }

    private var problem: OneTimePasswordSetup.Problem? {
        guard pictureProblem == nil, !value.isEmpty else { return pictureProblem }
        let problem = OneTimePasswordSetup.problem(with: value)
        // Every key is too short while it is being typed.
        return problem == .tooShort && focus.wrappedValue == .value(fieldID) ? nil : problem
    }

    private static func spaced(_ code: String) -> String {
        code.count == 6 ? code.prefix(3) + " " + code.suffix(3) : code
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture of the QR code. It is read on this Mac and not kept."
        Task { if let url = await panel.choose(appState).first { read { Self.data(in: url) } } }
    }

    private func useClipboard() {
        let board = ClipboardManager.board
        if let text = board.string(forType: .string), OneTimePasswordSetup.problem(with: text) == nil {
            value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return
        }
        let file = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
        let picture = board.data(forType: .png) ?? board.data(forType: .tiff)
        read { picture ?? file.flatMap(Self.data) }
    }

    /// Mapped, so a huge file dropped by mistake isn't loaded.
    private nonisolated static func data(in file: URL) -> Data? { try? Data(contentsOf: file, options: .mappedIfSafe) }

    private func read(_ picture: @escaping @Sendable () -> Data?) {
        EditorExtras.shared.isBusy = true
        let before = value
        Task {
            let found = await Task.detached { () -> Result<String, OneTimePasswordSetup.Problem> in
                do throws(OneTimePasswordSetup.Problem) {
                    guard let data = picture() else { throw .notAnImage }
                    return .success(try OneTimePasswordSetup.read(imageData: data))
                } catch {
                    return .failure(error)
                }
            }.value
            guard isCurrent() else { return }
            EditorExtras.shared.isBusy = false
            guard value == before else { return } // something was typed meanwhile
            switch found {
            case .success(let link): value = link
            case .failure(let problem): pictureProblem = problem
            }
        }
    }
}
