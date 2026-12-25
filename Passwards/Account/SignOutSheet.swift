import SwiftUI
import PasswardsCore
import PasswardsOrchestration

struct SignOutSheet: View {
    let appState: AppState
    let close: () -> Void
    @State private var risk: SignOutRisk?
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        SignOutPage(
            risk: risk, isWorking: isWorking, problem: problem,
            backUp: {
                close()
                // Its own dialog can't open over this one.
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    Backup.saveBackup(appState: appState)
                }
            },
            signOut: signOut, close: close)
        // Again after each change, since sync or the edit may finish meanwhile.
        .task(id: appState.sync.status) { await updateRisk() }
        .onChange(of: appState.vaultStore?.editorHasChanges) { Task { await updateRisk() } }
        .onLock(appState) { if !isWorking { close() } }
    }

    private func updateRisk() async {
        let now = await currentRisk()
        if !isWorking { risk = now } // while signing out, the vault is already gone
    }

    private func currentRisk() async -> SignOutRisk {
        let hasUnsentChanges = await appState.core.hasUnsentChanges()
        return SignOutRisk(
            hasUnsavedEdit: appState.vaultStore?.editorHasChanges == true,
            hasUnsentChanges: hasUnsentChanges, sync: appState.sync.status)
    }

    private func signOut() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            // Something may have changed since the warning was drawn.
            let now = await currentRisk()
            guard now == risk || now == .none else {
                risk = now
                isWorking = false
                return
            }
            if await DeviceReset.signOut(appState) {
                close()
            } else {
                problem = "Some files couldn’t be deleted, so you’re still signed in. Unlock Passwards and try again."
                isWorking = false
            }
        }
    }
}

struct SignOutPage: View {
    /// nil until it's known.
    let risk: SignOutRisk?
    let isWorking: Bool
    let problem: String?
    let backUp: () -> Void
    let signOut: () -> Void
    let close: () -> Void
    @State private var hasKit = false
    @State private var acceptsLoss = false

    private var losesData: Bool { risk == .unsentChanges || risk == .onlyOnThisMac }

    var body: some View {
        TransferPage(title: "Sign Out on This Mac", close: isWorking ? nil : close) {
            VStack(alignment: .leading, spacing: 15) {
                Text("Passwards removes your vault, Secret Key and settings from this Mac. Your account and what’s in iCloud stay.")
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                switch risk {
                case nil:
                    ProgressView().controlSize(.small).accessibilityLabel("Checking for changes that aren’t in iCloud")
                case .some(.none):
                    TransferNote(kind: .info, text: "Everything on this Mac is in iCloud.")
                case .unsentChanges:
                    TransferNote(kind: .error, text: "Some changes haven’t reached iCloud yet. Signing out now loses them. Wait until sync says “Up to date”, or save a backup.")
                case .onlyOnThisMac:
                    TransferNote(kind: .error, text: "Sync isn’t working on this Mac, so there may be items that exist nowhere else. Signing out deletes them for good. Save a backup first.")
                case .unsavedEdit:
                    TransferNote(kind: .error, text: "You’re editing an item and haven’t saved it. Save or cancel that in the main window first.")
                }
                if losesData {
                    Button("Save Encrypted Backup…", action: backUp).buttonStyle(FlatButtonStyle())
                }
                VStack(alignment: .leading, spacing: 9) {
                    SettingsCheckbox("I have my account password and my Secret Key", note: "You need both to come back. The Secret Key is on your Emergency Kit.", isOn: $hasKit)
                    if losesData {
                        SettingsCheckbox("I have a backup, or don’t need what’s only on this Mac", isOn: $acceptsLoss)
                    }
                }
                .disabled(isWorking)
                if let problem { TransferNote(kind: .error, text: problem) }
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
        } footer: {
            Button("Cancel", action: close).buttonStyle(.transferSecondary).disabled(isWorking)
            DestructiveButton("Sign Out", isWorking: isWorking, action: signOut)
                .disabled(isWorking || problem != nil || !hasKit || risk == nil || risk == .unsavedEdit || (losesData && !acceptsLoss))
        }
        .frame(width: 500, height: (losesData ? 380 : 300) + (problem == nil ? 0 : 60))
        // A new warning needs a new answer.
        .onChange(of: risk) { acceptsLoss = false }
    }
}

/// Not the default button, so Return can't press it by accident.
struct DestructiveButton: View {
    let title: String
    let isWorking: Bool
    let action: () -> Void

    init(_ title: String, isWorking: Bool, action: @escaping () -> Void) {
        self.title = title
        self.isWorking = isWorking
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .opacity(isWorking ? 0 : 1)
                .overlay { if isWorking { ProgressView().controlSize(.small) } }
        }
        .buttonStyle(Style())
        .accessibilityLabel(title)
    }

    private struct Style: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minWidth: 76, minHeight: 30)
                .background(Theme.strengthColor(.terrible), in: RoundedRectangle(cornerRadius: 6))
                .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
                .contentShape(Rectangle())
        }
    }
}
