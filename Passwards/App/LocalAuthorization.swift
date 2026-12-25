import AppKit
import LocalAuthentication
import PasswardsCore

/// User authorization for sensitive local actions (SSH signatures, CLI and
/// browser secret reads). Touch ID with login-password fallback; an explicit Allow/Deny alert
/// if neither device-auth is available. Shared so every consent prompt looks
/// and behaves the same.
@MainActor
enum LocalAuthorization {
    /// The prompt on screen and the ones waiting behind it.
    private static var open: Set<LAContext> = []
    private static var last: Task<Void, Never>?

    /// Invalidate `context` to take the prompt down again, answering no. Prompts
    /// are shown one at a time: the system may cancel one when another appears.
    static func request(reason: String, context: LAContext = LAContext()) async -> Bool {
        if TestMode.isOn { return await testAnswer() }
        open.insert(context)
        defer { open.remove(context) }
        let previous = last
        let answer = Task {
            await previous?.value
            return await ask(reason: reason, context: context)
        }
        last = Task { _ = await answer.value }
        return await answer.value
    }

    private static func ask(reason: String, context: LAContext) async -> Bool {
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        }
        // Taken down while it waited, which is not the same as having no way to ask.
        guard (error as? LAError)?.code != .invalidContext else { return false }
        let alert = NSAlert()
        alert.messageText = "Authorize Passwards access?"
        alert.informativeText = "A program is requesting to \(reason)."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Deny")
        return await FloatingAlert.ask(alert)
    }

    /// The test app never shows a system prompt: its data is made up. Launch it with
    /// `-testApproval deny` or `-testApproval delay:5` to try the other answers.
    private static func testAnswer() async -> Bool {
        let answer = UserDefaults.standard.string(forKey: "testApproval") ?? "allow"
        if answer.hasPrefix("delay:"), let seconds = Double(answer.dropFirst("delay:".count)) {
            try? await Task.sleep(for: .seconds(seconds))
        }
        return answer != "deny"
    }

    /// Takes down open prompts, answering no. Called when the vault locks.
    static func cancelAll() {
        open.forEach { $0.invalidate() }
        FloatingAlert.cancelAll()
    }
}
