import AppKit
import KeyboardShortcuts
import PasswardsCore
import PasswardsOrchestration
import SwiftUI

extension KeyboardShortcuts.Name {
    /// Only for a new installation: a shortcut once stored stays. macOS 27 uses ⇧⌘Space itself.
    static let toggleQuickAccess = Self("toggleQuickAccess", default: {
        if #available(macOS 27, *) { .init(.backslash, modifiers: [.command, .option]) } else { .init(.space, modifiers: [.command, .shift]) }
    }())
    static let lockApp = Self("lockApp", default: .init(.l, modifiers: [.command, .shift]))
}

/// The floating Quick Access panel: summon it over any app, find an item,
/// copy from it or open it, without bringing Passwards itself to the front.
final class QuickAccessController {
    private let appState: AppState
    private let model: QuickAccessModel
    private var panel: QuickAccessPanel?

    init(appState: AppState) {
        self.appState = appState
        model = QuickAccessModel(appState: appState)
        model.hide = { [weak self] in self?.hide() }
        followPhase()
        if TestMode.isOn { return } // the real app owns the global shortcuts
        KeyboardShortcuts.onKeyUp(for: .toggleQuickAccess) { [weak self] in
            self?.toggle()
        }
        KeyboardShortcuts.onKeyUp(for: .lockApp) { [weak self] in
            self?.appState.lock()
            self?.hide()
        }
        KeyboardShortcuts.onKeyUp(for: .showApp) { AppWindows.shared.showMain() }
    }

    func toggle() {
        if let panel, panel.isVisible { hide() } else { show() }
    }

    func show() {
        // Its panel doesn't activate the app, and right after the Mac wakes, nothing else
        // may have checked yet.
        appState.autoLock.check()
        let front = NSWorkspace.shared.frontmostApplication
        model.prepare(frontApp: front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front?.localizedName)
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.place()
        panel.makeKeyAndOrderFront(nil)
        model.requestFocus()
        // Once per lock, like the lock screen.
        appState.promptBiometricIfAppropriate()
    }

    func hide() {
        panel?.orderOut(nil)
        model.reset()
    }

    private func makePanel() -> QuickAccessPanel {
        let panel = QuickAccessPanel(content: QuickAccessView(model: model).interfaceSettings())
        panel.onKey = { [weak panel, model] in QuickAccessKeys.handle($0, in: panel, model: model) }
        panel.onResignKey = { [weak self] in
            guard let self else { return }
            // The Touch ID dialog takes the keyboard for a moment.
            if !appState.core.biometricPromptInFlight { hide() }
        }
        return panel
    }

    /// Goes with the vault: what was shown is gone as soon as it locks, and the items
    /// appear when it's unlocked, here or elsewhere.
    private func followPhase() {
        withObservationTracking {
            _ = appState.phase
            _ = appState.vaultStore?.isLoaded
            _ = appState.vaultStore?.summaries
            _ = appState.vaultStore?.activeCollectionID
            _ = appState.core.biometricPromptInFlight
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.phaseChanged()
                self?.followPhase()
            }
        }
    }

    private var shownPhase = AppPhase.loading
    private func phaseChanged() {
        let phase = appState.phase
        let isNew = phase != shownPhase
        shownPhase = phase
        if isNew, phase != .unlocked { model.reset() }
        guard let panel, panel.isVisible else { return }
        model.unlock.refresh()
        if phase == .unlocked { model.itemsChanged() }
        // Take the keyboard back after the Touch ID dialog.
        if !appState.core.biometricPromptInFlight, !panel.isKeyWindow {
            panel.makeKeyAndOrderFront(nil)
            model.unlock.requestFocus()
        }
    }
}

/// Borderless, over full-screen apps, and never the reason another app loses its place.
final class QuickAccessPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    var onResignKey: (() -> Void)?

    private static let positionKey = "quickAccessPosition"
    /// Where the user wants it. The frame can differ, to stay on the display.
    private var position: QuickAccessLogic.Position?
    private var isPlacing = false

    init(content: some View) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 550, height: 120),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        title = "Quick Access"
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        canHide = false // appears even while Passwards itself is hidden
        animationBehavior = .none

        let hosting = NSHostingView(rootView: content.onGeometryChange(for: CGSize.self, of: \.size) { [weak self] in self?.resize(to: $0) })
        hosting.sizingOptions = []
        contentView = hosting
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSWindow.didMoveNotification, object: self)
    }

    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    // Before the text field and before the app's own menu shortcuts.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Position

    /// Where it was dragged to last, on the display in use.
    func place() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let saved = UserDefaults.standard.array(forKey: Self.positionKey) as? [Double]
        let position = saved.flatMap { $0.count == 2 ? QuickAccessLogic.Position(x: $0[0], down: $0[1]) : nil } ?? .standard(on: area)
        self.position = position
        setFrameKeepingPosition(position.frame(size: frame.size, on: area))
    }

    /// Grows and shrinks downwards, moving up only when it would leave the display.
    private func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0, size != frame.size else { return }
        let area = (screen ?? .main)?.visibleFrame ?? frame
        setFrameKeepingPosition((position ?? .init(of: frame, on: area)).frame(size: size, on: area))
        invalidateShadow()
    }

    private func setFrameKeepingPosition(_ rect: NSRect) {
        isPlacing = true
        setFrame(rect, display: true)
        isPlacing = false
    }

    @objc private func moved() {
        guard !isPlacing, isVisible, let area = screen?.visibleFrame else { return }
        let position = QuickAccessLogic.Position(of: frame, on: area)
        self.position = position
        UserDefaults.standard.set([position.x, position.down], forKey: Self.positionKey)
    }
}
