import Foundation

/// Widths of the main window's three columns. The user's own widths are kept as
/// they set them; this fits them into the window as it is now.
public struct ColumnLayout: Equatable, Sendable {
    public static let sidebarRange = 210.0...340.0
    public static let listRange = 260.0...460.0
    /// What the item page needs to stay readable.
    public static let detailMinimum = 380.0

    public let sidebar: Double
    public let list: Double
    /// Too narrow for three columns: the sidebar opens over the content instead.
    public let isNarrow: Bool

    public init(window: Double, sidebar wantedSidebar: Double, list wantedList: Double, zoom: Double = 1) {
        func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
            min(max(value, range.lowerBound), range.upperBound)
        }
        let detail = Self.detailMinimum * zoom
        let smallest = (Self.sidebarRange.lowerBound + Self.listRange.lowerBound) * zoom + detail
        isNarrow = window < smallest
        // Take the missing space from the sidebar first, then from the list.
        let sidebarWidth = clamp(wantedSidebar, Self.sidebarRange) * zoom
        let listWidth = clamp(wantedList, Self.listRange) * zoom
        if isNarrow {
            sidebar = sidebarWidth
            list = min(listWidth, max(window - detail, Self.listRange.lowerBound * zoom))
        } else {
            sidebar = max(min(sidebarWidth, window - detail - listWidth), Self.sidebarRange.lowerBound * zoom)
            list = min(listWidth, window - detail - sidebar)
        }
    }
}
