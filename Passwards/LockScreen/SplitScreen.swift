import SwiftUI

/// The two flat tones of the main window with the app's mark on the line between
/// them. For everything shown before the vault is open.
struct SplitScreen<Content: View>: View {
    @ViewBuilder let content: Content
    @AppStorage("sidebarWidth") private var sidebarWidth = 257.0

    var body: some View {
        // Never so far right that the content gets squeezed.
        let divider = min(max(sidebarWidth, 210), 270)
        ZStack(alignment: .leading) {
            SplitBackdrop(divider: divider).ignoresSafeArea()
            HStack(spacing: 40) {
                AppIconImage(size: SplitBackdrop.markSize).accessibilityHidden(true)
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, divider - SplitBackdrop.markSize / 2)
            .padding(.trailing, 40)
            .frame(maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 560)
        .tint(Theme.accent)
    }
}

struct SplitBackdrop: View {
    static let markSize: CGFloat = 124
    let divider: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Theme.sidebarBackground.frame(width: divider)
            Theme.contentEdge.frame(width: 1)
            Theme.detailBackground
        }
    }
}

/// After unlocking: the lock screen fades away with a tick on the mark. The main
/// window is already there and usable underneath.
struct UnlockTick: ViewModifier {
    let phase: AppPhaseKind
    @State private var isShown = false
    @AppStorage("sidebarWidth") private var sidebarWidth = 257.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum AppPhaseKind { case locked, unlocked, other }

    func body(content: Content) -> some View {
        content
            .overlay {
                if isShown {
                    let divider = min(max(sidebarWidth, 210), 270)
                    ZStack(alignment: .leading) {
                        SplitBackdrop(divider: divider).ignoresSafeArea()
                        TickedMark()
                            .padding(.leading, divider - SplitBackdrop.markSize / 2)
                            .frame(maxHeight: .infinity)
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .onChange(of: phase) { old, new in
                guard old == .locked, new == .unlocked, !reduceMotion else { return isShown = false }
                isShown = true
                Task {
                    try? await Task.sleep(for: .milliseconds(180))
                    withAnimation(.easeOut(duration: 0.16)) { isShown = false }
                }
            }
    }
}

struct TickedMark: View {
    var body: some View {
        AppIconImage(size: SplitBackdrop.markSize)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Theme.color(token: "green"))
                    .font(.system(size: 34))
                    .padding(6)
            }
    }
}
