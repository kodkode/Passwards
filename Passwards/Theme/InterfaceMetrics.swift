import SwiftUI
import PasswardsOrchestration

/// The user's density and zoom. Views read it with `@Environment(\.interface)` and
/// size text and spacing through it, so zoomed text stays sharp.
nonisolated struct InterfaceMetrics: Equatable {
    var zoom = 1.0
    var isCompact = false

    static let zoomSteps = [0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]

    /// `points` at the current zoom.
    func callAsFunction(_ points: CGFloat) -> CGFloat { points * zoom }

    func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size * zoom, weight: weight)
    }

    // Density changes the spacing of the sidebar and the list only.
    var sidebarRowHeight: CGFloat { (isCompact ? 32 : WindowMetrics.sidebarRowHeight) * zoom }
    var listRowHeight: CGFloat { (isCompact ? 44 : 56) * zoom }
    var listIconSize: CGFloat { (isCompact ? 26 : 30) * zoom }
    var listHeaderHeight: CGFloat { (isCompact ? 34 : 46) * zoom }

    /// The next zoom step up (or down), staying within the steps.
    static func step(from zoom: Double, up: Bool) -> Double {
        (up ? zoomSteps.first { $0 > zoom + 0.01 } : zoomSteps.last { $0 < zoom - 0.01 }) ?? zoom
    }
}

extension EnvironmentValues {
    @Entry var interface = InterfaceMetrics()
}

/// Puts the saved density and zoom into the environment. Once per window.
private struct InterfaceSettings: ViewModifier {
    @AppStorage(SettingsKeys.interfaceZoom) private var zoom = 1.0
    @AppStorage(SettingsKeys.density) private var density = "comfortable"

    func body(content: Content) -> some View {
        content.environment(\.interface, InterfaceMetrics(zoom: min(max(zoom, 0.9), 2), isCompact: density == "compact"))
    }
}

extension View {
    func interfaceSettings() -> some View { modifier(InterfaceSettings()) }
}
