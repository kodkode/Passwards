import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Creates, shows, replaces and turns off the recovery code. A new code counts only
/// once the user has typed it back; until then nothing has changed.
struct RecoveryCodeSheet: View {
    let appState: AppState
    let close: () -> Void
    @State private var flow = RecoveryCodeFlow()

    var body: some View {
        RecoveryCodePages(
            flow: flow, hasCode: appState.hasRecoveryCode,
            approval: approval, activate: activate, turnOff: turnOff,
            kit: { EmergencyKitSheet(appState: appState, recoveryCode: $0, isApproved: true) { flow.isKitShown = false } },
            close: close)
        .onLock(appState) {
            flow.clear()
            close()
        }
        .onDisappear(perform: flow.clear)
    }

    private func approval(_ wanted: RecoveryCodeFlow.Wanted) -> AccountApproval {
        switch wanted {
        case .view:
            AccountApproval(
                "Recovery Code", text: "Show that it’s you to see the code.", touchIDReason: "show your recovery code",
                appState: appState, approved: reveal, close: close)
        case .create:
            // Making the code checks the password itself, so its answer is the approval.
            AccountApproval(
                appState.hasRecoveryCode ? "Replace Recovery Code" : "Set Up Recovery Code",
                text: "Enter your account password to make a new code.",
                canUseTouchID: false, checkPassword: prepare, checkTouchID: { .dismissed },
                approved: { flow.page = .new }, close: close)
        }
    }

    private func prepare(_ password: String) async -> ApprovalAnswer {
        do {
            let new = try await appState.core.whileUnlocked { try await appState.core.prepareRecoveryCode(currentPassword: password) }
            guard let new else { return .dismissed }
            flow.new = new
            return .approved
        } catch AppState.RecoveryError.wrongCurrentPassword {
            return .wrongPassword
        } catch {
            flow.problem = "A code couldn’t be made: \(accountProblem(error))"
            flow.page = .start
            return .dismissed
        }
    }

    private func reveal() {
        Task {
            guard let answer = await appState.core.whileUnlocked({ await appState.revealRecoveryCode() }) else { return }
            if let code = answer {
                flow.page = .view(code)
            } else {
                flow.problem = "The code couldn’t be read. Replace it with a new one."
                flow.page = .start
            }
        }
    }

    private func activate() {
        guard let new = flow.new, flow.typedMatches, !flow.isWorking else { return }
        flow.isWorking = true
        Task {
            do {
                try await appState.core.activateRecoveryCode(new)
                flow.typed = ""
                flow.problem = nil
                flow.page = .done(new.code.formatted)
                flow.new = nil
            } catch {
                flow.problem = "The code wasn’t turned on: \(accountProblem(error))"
            }
            flow.isWorking = false
        }
    }

    private func turnOff() {
        flow.isWorking = true
        flow.problem = nil
        Task {
            do {
                try await appState.disableRecovery()
                close()
            } catch {
                flow.problem = "The code is still on: \(accountProblem(error))"
            }
            flow.isWorking = false
        }
    }
}

@Observable
final class RecoveryCodeFlow {
    enum Wanted { case view, create }
    enum Page: Equatable {
        case start
        case approve(Wanted)
        case new, typeBack
        case done(String)
        case view(String)
    }

    var page = Page.start
    var new: AccountController.NewRecoveryCode?
    /// For drawing the pages without an account.
    var sample: RecoveryCode?
    var typed = ""
    var problem: String?
    var isWorking = false
    var isKitShown = false

    var code: RecoveryCode? { new?.code ?? sample }

    /// Case, spaces and dashes don't matter, and neither does leaving out the "RC".
    var typedMatches: Bool {
        guard let code else { return false }
        return RecoveryCode(parsing: typed) == code || RecoveryCode(parsing: RecoveryCode.version + typed) == code
    }

    func clear() {
        page = .start
        new = nil
        typed = ""
        isKitShown = false
    }
}

struct RecoveryCodePages<Kit: View>: View {
    @Bindable var flow: RecoveryCodeFlow
    let hasCode: Bool
    let approval: (RecoveryCodeFlow.Wanted) -> AccountApproval
    let activate: () -> Void
    let turnOff: () -> Void
    let kit: (String) -> Kit
    let close: () -> Void
    @State private var confirmsTurnOff = false
    @FocusState private var typing: Bool

    var body: some View {
        Group {
            switch flow.page {
            case .start: start
            case .approve(let wanted): approval(wanted)
            case .new: newCode
            case .typeBack: typeBack
            case .done(let code): result(code, isNew: true)
            case .view(let code): result(code, isNew: false)
            }
        }
        .frame(width: 500, height: 410)
        .sheet(isPresented: $flow.isKitShown) {
            if case .done(let code) = flow.page { kit(code) } else if case .view(let code) = flow.page { kit(code) }
        }
    }

    // MARK: Pages

    private var start: some View {
        TransferPage(title: "Recovery Code", close: close) {
            VStack(alignment: .leading, spacing: 14) {
                if hasCode {
                    Label("You have a recovery code", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.color(token: "green"))
                }
                paragraph("If you ever forget your account password, this code lets you choose a new one. It keeps working when you change the password.")
                TransferNote(text: "Whoever has the code and your iCloud data can open your vault. Keep it on paper, as safe as your passport.")
                if let problem = flow.problem { TransferNote(kind: .error, text: problem) }
                if hasCode {
                    HStack(spacing: 10) {
                        Button("Show the Code…") { go(.approve(.view)) }
                        Button("Replace…") { go(.approve(.create)) }
                        Button("Turn Off…") { confirmsTurnOff = true }
                        // It waits for iCloud, so that the code is dead there too.
                        if flow.isWorking { ProgressView().controlSize(.small).accessibilityLabel("Turning off the code") }
                    }
                    .buttonStyle(FlatButtonStyle())
                    .disabled(flow.isWorking)
                    .padding(.top, 4)
                    SettingsNote("Replacing makes the old code useless, except on backup files saved while it was valid.")
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
        } footer: {
            if hasCode {
                Button("Done", action: close).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
            } else {
                Button("Not Now", action: close).buttonStyle(.transferSecondary)
                Button("Continue") { go(.approve(.create)) }.buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
            }
        }
        .confirmationDialog("Turn off the recovery code?", isPresented: $confirmsTurnOff) {
            Button("Turn Off", role: .destructive, action: turnOff)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The code stops working on all your devices. If you then forget your account password, nobody can open your vault.")
        }
    }

    private var newCode: some View {
        TransferPage(title: "Write This Code Down", close: close) {
            VStack(alignment: .leading, spacing: 14) {
                steps("Step 1 of 2")
                paragraph("Write it on paper. On the next page you type it back, to be sure every character is right.")
                if let code = flow.code { SecretBox(label: "Recovery code", value: code.formatted) }
                SettingsNote("There is never a 0, O, 1, I, L or U in it.")
                TransferNote(kind: .info, text: notYet)
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
        } footer: {
            Button("I Wrote It Down") { go(.typeBack) }.buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
    }

    private var typeBack: some View {
        TransferPage(title: "Type the Code Back", back: { go(.new) }, close: close) {
            VStack(alignment: .leading, spacing: 14) {
                steps("Step 2 of 2")
                paragraph("Read it from your paper. Dashes, spaces and small letters are fine.")
                TextField("Recovery code", text: $flow.typed, prompt: Text(verbatim: "RC-XXXXX-XXXXX-…"))
                    .labelsHidden()
                    .font(.system(size: 14, design: .monospaced))
                    .autocorrectionDisabled()
                    .transferField()
                    .focused($typing)
                    .onSubmit(activate)
                    .accessibilityLabel("Recovery code")
                if isComplete, !flow.typedMatches {
                    SettingsProblem("This isn’t the code from the last page. Compare it with your paper, or go back to see it again.")
                }
                if let problem = flow.problem { TransferNote(kind: .error, text: problem) }
                TransferNote(kind: .info, text: notYet)
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
        } footer: {
            WorkingButton("Turn On", isWorking: flow.isWorking, action: activate).disabled(!flow.typedMatches || flow.isWorking)
        }
        .onAppear { typing = true }
    }

    private func result(_ code: String, isNew: Bool) -> some View {
        TransferPage(title: "Recovery Code", close: close) {
            VStack(alignment: .leading, spacing: 18) {
                if isNew {
                    TransferDone(title: "Your recovery code is on", detail: "Keep the paper somewhere safe, away from this Mac.")
                } else {
                    paragraph("Keep it on paper somewhere safe, away from this Mac.")
                }
                SecretBox(label: "Recovery code", value: code)
                SettingsNote("You can also put it on your Emergency Kit. That’s handy, but whoever finds the kit then has everything in one place.")
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
        } footer: {
            Button("Add to Emergency Kit…") { flow.isKitShown = true }.buttonStyle(.transferSecondary)
            Button("Done", action: close).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Parts

    private var notYet: String {
        hasCode ? "Nothing has changed yet. If you close this, your old code stays valid." : "Nothing has changed yet. If you close this, no code is set up."
    }

    /// Long enough to be wrong rather than unfinished.
    private var isComplete: Bool {
        let typed = flow.typed.uppercased().filter { !"- ".contains($0) }
        return typed.count >= RecoveryCode.length + (typed.hasPrefix(RecoveryCode.version) ? RecoveryCode.version.count : 0)
    }

    private func go(_ page: RecoveryCodeFlow.Page) {
        flow.problem = nil
        flow.page = page
    }

    private func steps(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.link)
    }

    private func paragraph(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
