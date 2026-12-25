import AppKit
import PasswardsCore
import PasswardsOrchestration
import UniformTypeIdentifiers

/// File-panel flows for the encrypted `.pwbackup` backup. Creating a backup needs
/// only an unlocked app (it's sealed under the master key); restoring needs the
/// account password + Secret Key, or a recovery code (handled by RestoreBackupSheet).
enum Backup {
    static var fileType: UTType { UTType(filenameExtension: BackupArchive.fileExtension) ?? .data }

    /// A backup file the user picked, with its readable header decoded.
    struct Chosen: Identifiable {
        let id = UUID()
        let data: Data
        let file: BackupFile
    }

    /// Opens the dialog that saves an encrypted backup of the whole vault.
    static func saveBackup(appState: AppState) {
        guard appState.phase == .unlocked else { return }
        let dialog = BackupDialog(
            hasRecoveryCode: appState.hasRecoveryCode,
            save: { includeRecovery in
                guard let url = await TransferWindow.chooseDestination(
                    name: defaultFileName(), fileExtension: BackupArchive.fileExtension,
                    message: "This backup is encrypted.") else { return nil }
                let backup = try await appState.makeBackup(includeRecovery: includeRecovery)
                try await Task.detached { try backup.data.write(to: url, options: .atomic) }.value
                return .init(url: url, missingFiles: backup.missingFiles)
            },
            close: TransferWindow.close
        )
        // Settings has a button for this too.
        let parent = NSApp.keyWindow.flatMap { $0.styleMask.contains(.titled) && !($0 is NSPanel) ? $0 : nil }
        TransferWindow.present(dialog, appState: appState, on: parent)
    }

    /// Prompts for a `.pwbackup` file and decodes its header. Returns nil if the
    /// user cancels or the file isn't a readable backup.
    static func chooseBackupFile() async -> Chosen? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [fileType]
        panel.message = "Choose a Passwards backup (.pwbackup)"
        guard let url = await TransferWindow.pick(panel) else { return nil }
        // Off the main thread: a backup with many files is large.
        let read = await Task.detached { () -> Chosen? in
            guard let data = try? Data(contentsOf: url), let file = try? BackupArchive.decode(data) else { return nil }
            return Chosen(data: data, file: file)
        }.value
        guard let read else {
            await notify("Couldn't read backup", "That file isn't a valid Passwards backup, or it was made by a newer version of the app.")
            return nil
        }
        return read
    }

    private static func defaultFileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Passwards Backup \(formatter.string(from: Date()))"
    }

    private static func notify(_ title: String, _ message: String) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        await FloatingAlert.ask(alert)
    }
}
