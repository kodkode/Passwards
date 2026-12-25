import AppKit
import PasswardsOrchestration
import UniformTypeIdentifiers

extension NSSavePanel {
    /// Asks where to save a file. Attached to the window in front: an item window floats
    /// above a panel of its own. A lock closes it, and `save` only runs while unlocked.
    static func ask(name: String, types: [UTType] = [], appState: AppState, _ save: @escaping (URL) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = types
        panel.nameFieldStringValue = name
        appState.onNextLock { [weak panel] in panel?.cancel(nil) }
        let answered = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url, appState.phase == .unlocked else { return }
            save(url)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: answered)
        } else {
            panel.begin(completionHandler: answered)
        }
    }
}

extension NSOpenPanel {
    /// Asks for files without `runModal`, which would hold up auto-lock. A lock closes
    /// the panel; then, and on Cancel, there are none.
    func choose(_ appState: AppState) async -> [URL] {
        if let file = TransferWindow.testFile { return [file] }
        appState.onNextLock { [weak self] in self?.cancel(nil) }
        // Not on a popover that is just closing.
        let window = [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self).first { $0.styleMask.contains(.titled) && !($0 is NSPanel) }
        let answer = if let window { await beginSheetModal(for: window) } else { await begin() }
        return answer == .OK && appState.phase == .unlocked ? urls : []
    }
}
