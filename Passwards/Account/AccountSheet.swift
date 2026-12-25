import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// What Settings may show and change.
enum SettingsAccess {
    case unlocked, locked
    /// Setting up, or the vault couldn't be opened.
    case noAccount
}

extension AppState {
    var settingsAccess: SettingsAccess {
        switch phase {
        case .unlocked: .unlocked
        case .locked, .loading: .locked
        case .onboarding, .databaseError: .noAccount
        }
    }
}

/// The dialogs for managing the account. All of them close when the vault locks.
enum AccountSheet: String, Identifiable {
    case secretKey, emergencyKit, changePassword, recoveryCode, setUpDevice, replaceCloud, signOut, reset
    var id: String { rawValue }

    /// Shows the dialog over the main window, for menus.
    static func present(_ sheet: AccountSheet, appState: AppState) {
        guard appState.phase == .unlocked else { return }
        TransferWindow.present(sheet.view(appState: appState, close: TransferWindow.close), appState: appState)
    }

    @ViewBuilder func view(appState: AppState, close: @escaping () -> Void) -> some View {
        switch self {
        case .secretKey: SecretKeySheet(appState: appState, close: close)
        case .emergencyKit: EmergencyKitSheet(appState: appState, close: close)
        case .changePassword: ChangePasswordSheet(appState: appState, close: close)
        case .recoveryCode: RecoveryCodeSheet(appState: appState, close: close)
        case .setUpDevice: SetUpDeviceSheet(appState: appState, close: close)
        case .replaceCloud: ReplaceCloudAccountSheet(appState: appState, close: close)
        case .signOut: SignOutSheet(appState: appState, close: close)
        case .reset: ResetSheet(appState: appState, close: close)
        }
    }
}

extension View {
    func accountSheet(_ sheet: Binding<AccountSheet?>, appState: AppState) -> some View {
        self.sheet(item: sheet) { $0.view(appState: appState) { sheet.wrappedValue = nil } }
    }
}
