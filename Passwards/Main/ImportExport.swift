import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Opens the import and export dialogs (see `Passwards/Transfer`).
enum ImportExport {
    /// `source` nil starts with the list of apps.
    static func showImport(appState: AppState, store: VaultStore, source: ImportSource? = nil) {
        guard let transfer = transfer(appState) else { return }
        let model = ImportModel(vaults: store.vaults, currentVaultID: store.vaultForNewItems, source: source, transfer: transfer) {
            await store.refresh()
        }
        let dialog = ImportDialog(model: model, close: TransferWindow.close) { vaultID in
            TransferWindow.close()
            store.show(.vault(vaultID))
        }
        TransferWindow.present(dialog, appState: appState, onClose: model.cancel)
    }

    static func showExport(appState: AppState, store: VaultStore, format: ExportFormat = .onePux) {
        guard let transfer = transfer(appState), let account = appState.account else { return }
        let model = ExportModel(
            vaults: store.vaults, format: format, transfer: transfer, accountID: account.id, email: account.email,
            checkPassword: { password in
                guard KeychainStore.loadSecretKey(accountID: account.id) != nil else { return .noSecretKey }
                return switch await appState.core.whileUnlocked({ await appState.verifyAccountPassword(password) }) {
                case true: .correct
                case false: .wrong
                case nil: .locked
                }
            },
            chooseDestination: { name, format in
                await TransferWindow.chooseDestination(
                    name: name, fileExtension: format.fileExtension,
                    message: "This file is not encrypted. Save it somewhere only you can open.")
            }
        )
        TransferWindow.present(ExportDialog(model: model, close: TransferWindow.close), appState: appState, onClose: model.cancel)
    }

    private static func transfer(_ appState: AppState) -> VaultTransfer? {
        guard appState.phase == .unlocked, let vaults = appState.vaultRepository,
              let items = appState.itemRepository, let attachments = appState.attachmentStore else { return nil }
        return VaultTransfer(vaults: vaults, items: items, attachments: attachments)
    }
}
