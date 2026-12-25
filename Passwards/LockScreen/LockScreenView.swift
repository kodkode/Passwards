import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// The lock screen, laid out like 1Password 8's: two tones with the mark on the line
/// between them, then the account's picture, the password field, and one quiet line
/// that says why it's locked or what went wrong.
struct LockScreenView: View {
    let appState: AppState
    @State private var model: UnlockModel
    @State private var showRecover = false

    init(appState: AppState) {
        self.appState = appState
        _model = State(initialValue: UnlockModel(appState: appState))
    }

    var body: some View {
        SplitScreen {
            VStack(alignment: .leading, spacing: 14) {
                DefaultAvatarView(size: 56)
                    .accessibilityElement()
                    .accessibilityLabel(appState.account?.email ?? "Account")
                    .help(appState.account?.email ?? "")
                VStack(spacing: 10) {
                    UnlockField(model: model)
                    if model.needsSecretKey { SecretKeyField(model: model) }
                }
                UnlockMessageLine(text: model.message)
                if appState.hasRecoveryCode {
                    Button("Forgot password?") { showRecover = true }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.link)
                }
            }
            .frame(width: 330)
        }
        .onAppear { model.refresh() }
        .sheet(isPresented: $showRecover) { RecoverWithCodeSheet(appState: appState) }
        // Touch ID is offered when the app is opened or activated (AppState), not when
        // this appears: a manual lock would ask to unlock again at once.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
        .onChange(of: appState.core.biometricPromptInFlight) { model.refresh() }
        .onDisappear { model.clear() }
    }
}
