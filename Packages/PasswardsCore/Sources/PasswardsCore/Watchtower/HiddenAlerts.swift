import Foundation

/// Item banners the user put off until tomorrow. They only leave the item's page;
/// Watchtower still counts them. Sealed, because the names say what's wrong with
/// which item.
public struct HiddenAlertsStore: Sendable {
    private let sealed: SealedValue<[String: Date]>

    public init(database: AppDatabase, keyStore: KeyStore) {
        sealed = SealedValue(database: database, keyStore: keyStore, name: "hiddenAlerts", purpose: "hidden-alerts")
    }

    public static func key(_ check: WatchtowerCheck, itemID: String) -> String { "\(check.rawValue)/\(itemID)" }

    /// `hidden` with one more alert hidden until midnight, without those that are over.
    public static func hiding(_ check: WatchtowerCheck, itemID: String, in hidden: [String: Date],
                              now: Date = Date(), calendar: Calendar = .current) -> [String: Date] {
        var hidden = hidden.filter { $0.value > now }
        hidden[key(check, itemID: itemID)] = calendar.nextDate(
            after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
        return hidden
    }

    public func save(_ hidden: [String: Date]) async throws { try await sealed.save(hidden) }
    public func load() async throws -> [String: Date] { try await sealed.load() ?? [:] }
}
