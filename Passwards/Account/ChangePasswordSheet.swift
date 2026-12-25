import SwiftUI
import PasswardsCore
import PasswardsOrchestration

struct ChangePasswordSheet: View {
    let appState: AppState
    let close: () -> Void
    @State private var form = ChangePasswordForm()

    var body: some View {
        ChangePasswordPage(form: form, hasRecoveryCode: appState.hasRecoveryCode, submit: change, close: close)
            .onLock(appState) {
                form.clear()
                close()
            }
            .onDisappear(perform: form.clear)
    }

    private func change() {
        guard form.canSubmit else { return }
        form.isWorking = true
        form.problem = nil
        Task {
            do {
                try await appState.changeAccountPassword(current: form.current, new: form.new)
                form.clear()
                form.isDone = true
            } catch AppState.PasswordChangeError.wrongCurrentPassword {
                form.currentProblem = "That isn’t your current password."
            } catch {
                form.problem = "The password wasn’t changed: \(accountProblem(error))"
            }
            form.isWorking = false
        }
    }
}

@Observable
final class ChangePasswordForm {
    var current = "" { didSet { if current != oldValue { currentProblem = nil } } }
    var new = ""
    var repeated = ""
    var currentProblem: String?
    var problem: String?
    var isWorking = false
    var isDone = false

    var newProblem: String? {
        guard !new.isEmpty else { return nil }
        return switch NewPasswordProblem.check(new, current: current) {
        case .tooShort: "Use at least \(NewPasswordProblem.minimumLength) characters."
        case .tooWeak: "Too easy to guess. Try four unrelated words."
        case .sameAsCurrent: "This is your current password."
        case nil: nil
        }
    }

    /// Only once it can no longer become the same by typing on.
    var repeatedProblem: String? {
        repeated.isEmpty || new.hasPrefix(repeated) ? nil : "The two new passwords are different."
    }

    var canSubmit: Bool { !current.isEmpty && !new.isEmpty && newProblem == nil && repeated == new && !isWorking }

    func clear() {
        current = ""
        new = ""
        repeated = ""
    }
}

struct ChangePasswordPage: View {
    @Bindable var form: ChangePasswordForm
    let hasRecoveryCode: Bool
    let submit: () -> Void
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TransferPage(title: "Change Account Password", close: form.isWorking ? nil : close) {
            if form.isDone { done } else { fields }
        } footer: {
            if form.isDone {
                Button("Done", action: close).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
            } else {
                WorkingButton("Change Password", isWorking: form.isWorking, action: submit).disabled(!form.canSubmit)
            }
        }
        .frame(width: 480, height: height)
    }

    /// Grows with the messages, so none is cut off.
    private var height: CGFloat {
        guard !form.isDone else { return 440 }
        return 440 + (form.currentProblem == nil ? 0 : 24) + (form.repeatedProblem == nil ? 0 : 24) + (form.problem == nil ? 0 : 60)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose something you can remember and type. Your Secret Key and your items stay the same.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            field("Current password", text: $form.current, problem: form.currentProblem).focused($focused)
            VStack(alignment: .leading, spacing: 7) {
                field("New password", text: $form.new, problem: nil)
                if !form.new.isEmpty {
                    let score = PasswordStrength.score(form.new)
                    HStack(spacing: 10) {
                        StrengthBar(score: score, showLabel: false).frame(width: 130)
                        Text(form.newProblem ?? score.label)
                            .font(.system(size: 12))
                            .foregroundStyle(form.newProblem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.strengthColor(.terrible)))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(form.newProblem ?? "Strength: \(score.label)")
                }
            }
            field("New password again", text: $form.repeated, problem: form.repeatedProblem)
            if let problem = form.problem { TransferNote(kind: .error, text: problem) }
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .onAppear { focused = true }
    }

    private func field(_ label: String, text: Binding<String>, problem: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12.5, weight: .medium)).accessibilityHidden(true)
            AccountPasswordField(label, text: text, submit: submit)
            if let problem { SettingsProblem(problem) }
        }
    }

    private var done: some View {
        VStack(spacing: 22) {
            TransferDone(title: "Your password is changed", detail: "Use the new one from now on, here and on your other devices.")
            VStack(alignment: .leading, spacing: 9) {
                TransferNote(kind: .info, text: "If the old password is written on your Emergency Kit, cross it out and write the new one.")
                TransferNote(kind: .info, text: "Backups made before today still open with the old password.")
                if hasRecoveryCode { TransferNote(kind: .info, text: "Your recovery code still works.") }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
    }
}
