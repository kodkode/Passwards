import AppKit
import SwiftUI

/// The short notice at the bottom of a window. `store.showToast` decides what it says.
struct ToastHost: View {
    let store: VaultStore
    /// Any window or sheet but the main one, which also shows what has no other place.
    let itemWindow: Bool
    @State private var window: ObjectIdentifier?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func isMine(_ toast: Toast) -> Bool { toast.window.map { $0 == window } ?? !itemWindow }

    var body: some View {
        ZStack {
            if let toast = store.toast, isMine(toast) {
                content(toast)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: store.toast?.id)
        .padding(.bottom, 18)
        .padding(.horizontal, 20)
        .background(ToastWindowReader { old, new in
            window = new
            // From a sheet that closes, the notice goes to the window under it.
            if let old, store.toast?.window == old { store.toast?.window = ToastWindows.inFront }
        })
    }

    private func content(_ toast: Toast) -> some View {
        HStack(spacing: 12) {
            Text(toast.message)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.middle)
            ForEach(toast.actions, id: \.title) { action in
                Button(action.title) {
                    store.closeToast(toast.id)
                    Task { await action.run() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(.sRGB, red: 0.52, green: 0.74, blue: 1))
            }
            Button {
                store.closeToast(toast.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .foregroundStyle(.white)
        .padding(.leading, 15)
        .padding(.trailing, 9)
        .frame(height: 36)
        .background {
            RoundedRectangle(cornerRadius: 9).fill(Color(.sRGB, white: 0.22))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 3)
        }
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.16), lineWidth: 1) }
        .accessibilityElement(children: .contain)
    }
}

/// Knows which window the person is looking at: the one with the keyboard, or, while a
/// panel or a sheet without a notice of its own has it, the one that had it before.
enum ToastWindows {
    private static let hosts = NSHashTable<NSWindow>.weakObjects()
    private static weak var last: NSWindow?

    static var inFront: ObjectIdentifier? {
        update()
        return last.flatMap { $0.isVisible && hosts.contains($0) ? ObjectIdentifier($0) : nil }
    }

    /// A sheet hands over to the window it hangs from.
    fileprivate static func update() {
        var window = NSApp.keyWindow
        while let candidate = window, !hosts.contains(candidate) { window = candidate.sheetParent }
        if let window { last = window }
    }

    fileprivate static func add(_ window: NSWindow) { hosts.add(window); update() }
    fileprivate static func remove(_ window: NSWindow) { hosts.remove(window) }
}

private struct ToastWindowReader: NSViewRepresentable {
    let changed: (_ old: ObjectIdentifier?, _ new: ObjectIdentifier?) -> Void

    final class Reader: NSView {
        var changed: (ObjectIdentifier?, ObjectIdentifier?) -> Void = { _, _ in }
        private weak var host: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== host else { return }
            let ids = (host.map(ObjectIdentifier.init), window.map(ObjectIdentifier.init))
            if let host {
                ToastWindows.remove(host)
                NotificationCenter.default.removeObserver(self)
            }
            host = window
            if let window {
                ToastWindows.add(window)
                NotificationCenter.default.addObserver(self, selector: #selector(update), name: NSWindow.didBecomeKeyNotification, object: nil)
            }
            Task { changed(ids.0, ids.1) } // not in the middle of an update
        }

        @objc private func update() { ToastWindows.update() }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.changed = changed
        return view
    }

    func updateNSView(_ view: Reader, context: Context) { view.changed = changed }
}
