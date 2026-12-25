import AppKit
import PasswardsOrchestration
import PasswardsCore
import SwiftUI
import UniformTypeIdentifiers

/// Shows the import, export and backup dialogs as a sheet, so a menu command can
/// open one without the window's own views knowing about it. One at a time.
enum TransferWindow {
    private static var window: NSWindow?
    private static weak var parent: NSWindow?
    private static var onClose: (() -> Void)?
    private static weak var filePanel: NSSavePanel?

    /// `onClose` runs however the dialog ends; it must cancel any work in progress.
    static func present(_ content: some View, appState: AppState, on parent: NSWindow? = nil, onClose: @escaping () -> Void = {}) {
        if let window {
            // Not while it waits behind another sheet: that would tear it loose.
            if window.isVisible { window.makeKeyAndOrderFront(nil) }
            return
        }
        let host = NSHostingController(rootView: content)
        let sheet = NSWindow(contentViewController: host)
        sheet.styleMask = [.titled]
        sheet.isReleasedWhenClosed = false
        window = sheet
        self.onClose = onClose
        closeOnLock(appState, sheet)

        NSApp.activate()
        if let parent = parent ?? mainWindow {
            if parent.isMiniaturized { parent.deminiaturize(nil) }
            parent.makeKeyAndOrderFront(nil)
            sheet.appearance = parent.appearance // the app's own light or dark choice
            self.parent = parent
            // Waits its turn if another sheet is still open.
            parent.beginSheet(sheet)
        } else {
            sheet.center()
            sheet.makeKeyAndOrderFront(nil)
        }
    }

    /// Not `.onLock`, which only works in a view on screen: a dialog still waiting
    /// behind another sheet would then appear over the lock screen.
    private static func closeOnLock(_ appState: AppState, _ sheet: NSWindow) {
        withObservationTracking { _ = appState.core.lockCount } onChange: {
            Task { @MainActor in if window === sheet { close() } }
        }
    }

    static func close() {
        filePanel?.cancel(nil)
        guard let sheet = window else { return }
        window = nil
        onClose?()
        onClose = nil
        parent?.endSheet(sheet) // also takes a waiting one out of the queue
        sheet.orderOut(nil)
        // Drops what was typed or decrypted, once the view that called us is done.
        Task { sheet.contentViewController = nil }
    }

    /// The main window, not Quick Access, Settings or Help.
    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
            ?? NSApp.mainWindow
            ?? NSApp.windows.first { $0.canBecomeMain && $0.isVisible }
    }

    // MARK: File panels

    static func chooseFile(ofTypes extensions: [String]) async -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = extensions.compactMap { .init(filenameExtension: $0) }
        panel.prompt = "Choose"
        return await run(panel)
    }

    static func chooseDestination(name: String, fileExtension: String, message: String) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: fileExtension) ?? .data]
        panel.nameFieldStringValue = "\(name).\(fileExtension)"
        panel.message = message
        return await run(panel)
    }

    /// For a panel that belongs to no transfer dialog.
    static func pick(_ panel: NSSavePanel) async -> URL? {
        if let testFile { return testFile }
        return await panel.begin() == .OK ? panel.url : nil
    }

    /// Panels run in another process, which a test can't type into.
    static var testFile: URL? {
        guard TestMode.isOn, let name = UserDefaults.standard.string(forKey: "testPanelFile") else { return nil }
        return FileManager.default.temporaryDirectory.appending(path: name)
    }

    /// Closed again if the vault locks. Not `runModal`, which would hold up auto-lock.
    private static func run(_ panel: NSSavePanel) async -> URL? {
        if let testFile { return testFile }
        guard let window else { return nil }
        filePanel = panel
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }
}
