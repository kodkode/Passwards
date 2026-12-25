import AppKit

/// Shows an alert in a window of its own and waits for the answer. For async code,
/// where `runModal` would hold up every other main-actor task, auto-lock included,
/// until somebody answers.
final class FloatingAlert: NSObject {
    private static var open: [FloatingAlert] = []

    private let alert: NSAlert
    private var answer: CheckedContinuation<Bool, Never>?

    /// True if the first button was pressed. The last one also answers to Escape. No
    /// answer in time, or a lock meanwhile, is a no.
    @discardableResult
    static func ask(_ alert: NSAlert, timeout: Duration = .seconds(120)) async -> Bool {
        let question = FloatingAlert(alert)
        let limit = Task {
            try await Task.sleep(for: timeout)
            question.finish(false)
        }
        defer { limit.cancel() }
        return await withCheckedContinuation { question.show($0) }
    }

    /// Answers every open one with no. Called when the vault locks.
    static func cancelAll() {
        for question in open { question.finish(false) }
    }

    private init(_ alert: NSAlert) { self.alert = alert }

    private func show(_ answer: CheckedContinuation<Bool, Never>) {
        self.answer = answer
        Self.open.append(self)
        // Only `runModal` gives the buttons something to do.
        if alert.buttons.isEmpty { alert.addButton(withTitle: "OK") }
        for button in alert.buttons {
            button.target = self
            button.action = #selector(pressed)
        }
        if alert.buttons.count > 1 { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        alert.layout()
        // Stays in view while the user looks at the program that asked.
        (alert.window as? NSPanel)?.hidesOnDeactivate = false
        alert.window.level = .modalPanel
        alert.window.center()
        NSApp.activate()
        alert.window.makeKeyAndOrderFront(nil)
    }

    @objc private func pressed(_ button: NSButton) { finish(button === alert.buttons.first) }

    private func finish(_ isYes: Bool) {
        guard let answer else { return }
        self.answer = nil
        Self.open.removeAll { $0 === self }
        alert.window.orderOut(nil)
        answer.resume(returning: isYes)
    }
}
