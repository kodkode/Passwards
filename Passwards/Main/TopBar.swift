import AppKit
import SwiftUI

/// 1Password 8's window metrics, measured from the real app (dark theme).
nonisolated enum WindowMetrics {
    static let topBarHeight: CGFloat = 48.5
    /// Vertical center of the traffic lights and the top-bar controls.
    static let topBarCenter: CGFloat = 22
    /// Where the sidebar toggle ends, for when the sidebar is hidden.
    static let windowControlsWidth: CGFloat = 122
    static let sidebarRowHeight: CGFloat = 43
}

/// The flat bar above the list and detail: back/forward, search, New Item.
/// Hand-built because the system toolbar wraps every item in a glass capsule.
/// Its shortcuts are in the menus (`AppCommands`).
struct TopBar: View {
    let store: VaultStore
    /// The account, or the collection the search is limited to.
    let scopeName: String
    let pane: FocusState<MainPane?>.Binding

    var body: some View {
        HStack(spacing: 0) {
            arrow("arrow.left", "Back", keys: "⌘[", enabled: store.canGoBack) { store.goBack() }
            arrow("arrow.right", "Forward", keys: "⌘]", enabled: store.canGoForward) { store.goForward() }
            SearchField(store: store, prompt: "Search in \(scopeName)", pane: pane)
                .frame(maxWidth: 645)
                .padding(.leading, 5)
                .layoutPriority(1)
            Spacer(minLength: 14)
            Button { store.requestNewItem() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 13, weight: .medium))
                    Text("New Item").font(.system(size: 14))
                }
                .foregroundStyle(.white)
                .frame(width: 112, height: 29)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("New Item (⌘N)")
        }
        .padding(.trailing, 8)
        .frame(height: WindowMetrics.topBarCenter * 2)
        .frame(height: WindowMetrics.topBarHeight, alignment: .top)
        .background(WindowDragArea())
    }

    private func arrow(_ symbol: String, _ name: String, keys: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(enabled ? Color.primary.opacity(0.85) : Color.primary.opacity(0.4))
                .frame(width: 27.5, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help("\(name) (\(keys))")
        .accessibilityLabel(name)
    }
}

/// Lets empty parts of the custom top bar move the window, and honors the
/// system's double-click-the-title-bar setting.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2 else {
                window?.performDrag(with: event)
                return
            }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window?.performMiniaturize(nil)
            case "None": break
            default: window?.performZoom(nil)
            }
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// An invisible grab strip on a column edge. `width` is what the user chose,
/// `shown` what fits in the window right now.
struct ColumnResizer: View {
    @Binding var width: Double
    let shown: Double
    let zoom: Double
    let range: ClosedRange<Double>
    @State private var startWidth: Double?

    var body: some View {
        Color.clear
            .frame(width: 8)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = startWidth ?? shown / zoom
                        startWidth = start
                        width = min(max(start + drag.translation.width / zoom, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in startWidth = nil }
            )
            .accessibilityHidden(true)
    }
}
