import Foundation

/// Which rows of a list are selected, following the usual Mac click and arrow-key
/// rules. `order` is always the rows as shown, top to bottom.
public struct ListSelection: Equatable, Sendable {
    public private(set) var ids: Set<String>
    /// The row arrow keys move from; it keeps its index so that they carry on from
    /// the same spot after the row is deleted.
    public private(set) var cursor: String?
    private var cursorIndex = 0
    /// Where a Shift selection starts.
    private var anchor: String?

    public init(_ id: String? = nil) {
        ids = id.map { [$0] } ?? []
        cursor = id
        anchor = id
    }

    /// The selected row, if it's the only one.
    public var single: String? { ids.count == 1 ? ids.first : nil }

    /// Plain click.
    public mutating func select(_ id: String, in order: [String]) {
        ids = [id]
        anchor = id
        setCursor(id, in: order)
    }

    /// Command-click.
    public mutating func toggle(_ id: String, in order: [String]) {
        if ids.remove(id) == nil { ids.insert(id) }
        anchor = id
        setCursor(id, in: order)
    }

    /// Shift-click: everything between the anchor and `id`.
    public mutating func extend(to id: String, in order: [String]) {
        guard let anchor, let start = order.firstIndex(of: anchor), let end = order.firstIndex(of: id) else {
            return select(id, in: order)
        }
        ids = Set(order[min(start, end)...max(start, end)])
        setCursor(id, in: order)
    }

    /// Arrow keys. Returns the row to scroll to.
    @discardableResult
    public mutating func move(by step: Int, extending: Bool = false, in order: [String]) -> String? {
        guard !order.isEmpty else { return nil }
        let target: Int
        if let cursor, let index = order.firstIndex(of: cursor) {
            target = min(max(index + step, 0), order.count - 1)
        } else if cursor != nil {
            // The row is gone; the next one has moved into its place.
            target = min(max(step > 0 ? cursorIndex : cursorIndex - 1, 0), order.count - 1)
        } else {
            target = step > 0 ? 0 : order.count - 1
        }
        if extending { extend(to: order[target], in: order) } else { select(order[target], in: order) }
        return order[target]
    }

    public mutating func selectAll(_ order: [String]) {
        ids = Set(order)
        anchor = order.first
        cursor = cursor.flatMap { order.contains($0) ? $0 : nil } ?? order.first
    }

    /// Clears the selection but remembers the spot for the arrow keys.
    public mutating func deselect() {
        ids = []
        anchor = nil
    }

    /// Drops rows that are no longer there.
    public mutating func prune(to existing: Set<String>) {
        ids.formIntersection(existing)
        if let anchor, !existing.contains(anchor) { self.anchor = nil }
    }

    private mutating func setCursor(_ id: String, in order: [String]) {
        cursor = id
        if let index = order.firstIndex(of: id) { cursorIndex = index }
    }

    public static func == (a: Self, b: Self) -> Bool { a.ids == b.ids && a.cursor == b.cursor && a.anchor == b.anchor }
}
