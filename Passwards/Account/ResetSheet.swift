import SwiftUI
import PasswardsOrchestration

/// Deletes everything on this Mac, also when the password is forgotten, so it works
/// while locked. Typing the word keeps a stray click from doing it.
struct ResetSheet: View {
    let appState: AppState
    var backupAdvice: String?
    let close: () -> Void
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        ResetPage(isWorking: isWorking, backupAdvice: backupAdvice, problem: problem, erase: erase, close: close)
            .onLock(appState) { if !isWorking { close() } }
    }

    static let failure = "The files couldn’t all be deleted. Nothing else was removed, so you can try again."

    private func erase() {
        guard !isWorking else { return }
        isWorking = true
        problem = nil
        Task {
            if await DeviceReset.signOut(appState) {
                close()
            } else {
                problem = Self.failure
            }
            isWorking = false
        }
    }
}

struct ResetPage: View {
    let isWorking: Bool
    var backupAdvice: String?
    let problem: String?
    let erase: () -> Void
    let close: () -> Void
    @State private var typed = ""

    private static let word = "ERASE"
    private var isConfirmed: Bool { typed.trimmingCharacters(in: .whitespaces) == Self.word }

    var body: some View {
        TransferPage(title: "Reset Passwards on This Mac", close: isWorking ? nil : close) {
            VStack(alignment: .leading, spacing: 14) {
                TransferNote(kind: .error, text: "This deletes every item, attachment, key and setting on this Mac. It can’t be undone.")
                Text("What’s in iCloud stays. To get it back you need your account password and your Secret Key, or a recovery code. Items that never reached iCloud, or a backup, are gone.")
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                if let backupAdvice {
                    Text(backupAdvice).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Type \(Self.word) to confirm").font(.system(size: 12.5, weight: .medium)).accessibilityHidden(true)
                    TextField("Type \(Self.word) to confirm", text: $typed, prompt: Text(verbatim: ""))
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .transferField()
                        .disabled(isWorking)
                        .accessibilityLabel("Type \(Self.word) to confirm")
                }
                if let problem { TransferNote(kind: .error, text: problem) }
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .padding(.bottom, 20)
        } footer: {
            Button("Cancel", action: close).buttonStyle(.transferSecondary).disabled(isWorking)
            DestructiveButton("Delete Everything", isWorking: isWorking, action: erase).disabled(!isConfirmed || isWorking)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
