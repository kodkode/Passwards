import PasswardsOrchestration
import SwiftUI

/// Offered once the vault is open for the first time on this Mac, however it got here.
struct TouchIDOffer: View {
    let appState: AppState
    let close: () -> Void
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "touchid").font(.system(size: 44)).foregroundStyle(Theme.accent).accessibilityHidden(true)
            Text("Unlock with Touch ID?").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("Open Passwards with your fingerprint. Now and then it still asks for your account password, so you don’t forget it.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let error { TransferNote(kind: .error, text: error) }
            HStack(spacing: 10) {
                Button("Not Now", action: close).buttonStyle(.transferSecondary).keyboardShortcut(.cancelAction)
                Button(error == nil ? "Turn On Touch ID" : "Try Again", action: turnOn)
                    .buttonStyle(.transferPrimary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
        .padding(26)
        .frame(width: 380)
        .background(Theme.detailBackground)
        .tint(Theme.accent)
    }

    private func turnOn() {
        Task {
            do {
                try await appState.core.enableTouchID()
                close()
            } catch {
                self.error = "Touch ID couldn’t be turned on. You can try again here, or later in Settings under Security."
            }
        }
    }
}
