import SwiftUI
import PasswardsOrchestration

extension AppState {
    /// Runs `action` at the next lock. Unlike `.onLock` it doesn't need a view on
    /// screen, so it also reaches minimized windows and the system's own panels.
    func onNextLock(_ action: @escaping @MainActor () -> Void) {
        withObservationTracking { _ = core.lockCount } onChange: { Task { @MainActor in action() } }
    }
}

/// Put in the background of a window's content: closes the window at every lock,
/// with the sheet on it.
struct ClosesOnLock: NSViewRepresentable {
    let appState: AppState

    final class WindowView: NSView {
        func watch(_ appState: AppState) {
            appState.onNextLock { [weak self, weak appState] in
                guard let self, let appState else { return }
                if let window {
                    if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
                    window.close()
                }
                watch(appState) // the system may use the window again
            }
        }
    }

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.watch(appState)
        return view
    }

    func updateNSView(_ nsView: WindowView, context: Context) {}
}
