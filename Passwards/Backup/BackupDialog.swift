import SwiftUI
import PasswardsCore

/// Saves an encrypted backup of the whole vault.
struct BackupDialog: View {
    enum Page {
        case form
        case working
        case done(Saved)
    }

    struct Saved {
        let url: URL
        /// Titles of items whose attached file isn’t on this Mac, one per file.
        let missingFiles: [String]
    }

    /// A code can open every backup made while it was active, so it can be left out.
    let hasRecoveryCode: Bool
    /// Asks where to save and writes the file; nil when the user cancelled.
    let save: (_ allowsRecoveryCode: Bool) async throws -> Saved?
    let close: () -> Void

    @State var page: Page = .form
    @State private var allowsRecoveryCode = true
    @State private var message: String?

    var body: some View {
        Group {
            switch page {
            case .form: form
            case .working:
                TransferPage(title: "Encrypted Backup") {
                    TransferProgress(title: "Saving your backup…", detail: "Attached files can make this take a moment.")
                } footer: {
                    EmptyView()
                }
            case .done(let saved): done(saved)
            }
        }
        .frame(width: 480, height: hasRecoveryCode || hasMissingFiles ? 400 : 330)
    }

    private var hasMissingFiles: Bool {
        if case .done(let saved) = page { !saved.missingFiles.isEmpty } else { false }
    }

    private var form: some View {
        TransferPage(title: "Encrypted Backup", close: close) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Saves every vault, item and attached file in one encrypted file. Keep it on another disk or in another place, in case this Mac is lost.")
                Text("To restore it, you’ll need the account password you use now and your Secret Key. Your Emergency Kit has the Secret Key.")
                    .foregroundStyle(.secondary)
                if hasRecoveryCode {
                    VStack(alignment: .leading, spacing: 5) {
                        Toggle("Also allow my recovery code to open this backup", isOn: $allowsRecoveryCode).toggleStyle(.checkbox)
                        Text("The code you have now will always open this file, even if you replace the code or turn it off later.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 20)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transferCard()
                }
                if let message { TransferNote(kind: .error, text: message) }
            }
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
            .padding(.top, 6)
        } footer: {
            Button("Cancel", action: close).buttonStyle(.transferSecondary)
            Button("Save Backup…", action: start).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
    }

    private func done(_ saved: Saved) -> some View {
        TransferPage(title: "Encrypted Backup", close: close) {
            VStack(spacing: 18) {
                TransferDone(title: "Backup saved", detail: "Saved to “\(saved.url.lastPathComponent)”. The file is encrypted.")
                if !saved.missingFiles.isEmpty { TransferNote(text: Self.missing(saved.missingFiles)) }
            }
            .padding(.horizontal, 24)
            .padding(.top, saved.missingFiles.isEmpty ? 40 : 12)
        } footer: {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved.url]) }.buttonStyle(.transferSecondary)
            Button("Done", action: close).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
    }

    private static func missing(_ files: [String]) -> String {
        var titles: [String] = []
        for title in files where !titles.contains(title) { titles.append(title) }
        let names = titles.count > 4 ? titles.prefix(3) + ["\(titles.count - 3) more items"] : titles[...]
        return (files.count == 1 ? "1 attached file isn’t on this Mac and is not in the backup"
                : "\(files.count) attached files aren’t on this Mac and are not in the backup")
            + ", from \(names.formatted(.list(type: .and)))."
    }

    private func start() {
        message = nil
        page = .working
        Task {
            do {
                page = try await save(hasRecoveryCode && allowsRecoveryCode).map(Page.done) ?? .form
            } catch {
                page = .form
                message = "The backup wasn’t saved. \(error.localizedDescription)"
            }
        }
    }
}
