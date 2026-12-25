import CoreGraphics
import Foundation
import PasswardsCore

/// The parts of Quick Access that can be tested without a window.
public enum QuickAccessLogic {
    // MARK: Before typing

    /// What to offer before anything is typed: items for the app in front, then the
    /// ones used most and last, then favorites, topped up with recently changed ones.
    /// `items` must leave out archived and deleted ones.
    public static func suggestions(
        _ items: [ItemSummary], usage: [String: ItemUsage], frontApp: String?, now: Date = Date(), limit: Int = 12
    ) -> [ItemSummary] {
        let byName = items.sorted { $0.overview.title.localizedStandardCompare($1.overview.title) == .orderedAscending }
        let forApp = frontApp.map { app in byName.filter { matches($0.overview, app: app) } } ?? []
        let used = byName.compactMap { item in usage[item.id].map { (item, score($0, now: now)) } }
            .sorted { $0.1 > $1.1 }.map(\.0)
        let favorites = byName.filter(\.overview.isFavorite)
        let recent = items.sorted { $0.updatedAt > $1.updatedAt }.prefix(8)

        var seen = Set<String>()
        var result = (forApp.prefix(6) + used.prefix(8) + favorites).filter { seen.insert($0.id).inserted }
        for item in recent where result.count < 8 && seen.insert(item.id).inserted { result.append(item) }
        return Array(result.prefix(limit))
    }

    /// Often and lately: a use counts half as much after a week.
    static func score(_ usage: ItemUsage, now: Date) -> Double {
        let weeks = max(0, now.timeIntervalSince(usage.lastUsed)) / (7 * 86400)
        return (1 + log2(Double(max(usage.count, 1)))) * pow(0.5, weeks)
    }

    /// Whether an item is for the app called `app`, by its title or its website.
    static func matches(_ overview: ItemOverview, app: String) -> Bool {
        let name = squeezed(app)
        guard name.count > 1 else { return false }
        if squeezed(overview.title) == name { return true }
        let words = overview.title.split { !$0.isLetter && !$0.isNumber }.map { squeezed(String($0)) }
        if words.contains(name) { return true }
        return overview.allWebsites.contains { website in
            guard let domain = WatchtowerAuditor.registrableDomain(website) else { return false }
            // "zoom.us" is both an app's name and its website.
            return squeezed(domain) == name || domain.split(separator: ".").first.map { squeezed(String($0)) } == name
        }
    }

    private static func squeezed(_ text: String) -> String {
        String(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber })
    }

    // MARK: Keys

    public enum EscapeStep: Equatable, Sendable { case back, clear, close }

    /// Esc leaves the item's actions, then clears the search, then closes.
    public static func escape(isShowingItem: Bool, text: String) -> EscapeStep {
        isShowingItem ? .back : text.isEmpty ? .close : .clear
    }

    /// The row after pressing ↑ or ↓, wrapping around.
    public static func step(from index: Int, by step: Int, count: Int) -> Int {
        count == 0 ? 0 : ((index + step) % count + count) % count
    }

    // MARK: Position

    /// Where the panel's top center is, from the top center of the screen. Kept this way
    /// so it fits another display, and so the panel grows downwards.
    public struct Position: Equatable, Sendable {
        public var x: Double
        public var down: Double

        public init(x: Double, down: Double) {
            self.x = x
            self.down = down
        }

        public init(of panel: CGRect, on screen: CGRect) {
            self.init(x: panel.midX - screen.midX, down: screen.maxY - panel.maxY)
        }

        public static func standard(on screen: CGRect) -> Position { Position(x: 0, down: screen.height * 0.22) }

        /// `size` placed there, moved as little as needed to be all on `screen`.
        public func frame(size: CGSize, on screen: CGRect) -> CGRect {
            let left = min(max(screen.midX + x - size.width / 2, screen.minX), max(screen.maxX - size.width, screen.minX))
            let top = min(max(screen.maxY - down, screen.minY + size.height), screen.maxY)
            return CGRect(x: left, y: top - size.height, width: size.width, height: size.height)
        }
    }
}
