/// The reminder ahead of a date field, as offered in the editor.
public enum ExpiryReminder {
    public static let choices: [(days: Int, title: String)] = [
        (14, "2 weeks before"), (30, "1 month before"), (60, "2 months before"),
        (90, "3 months before"), (180, "6 months before"), (300, "10 months before"),
    ]

    public static func title(days: Int) -> String {
        choices.first { $0.days == days }?.title ?? "\(days) days before"
    }

    public static func defaultDays(for category: Category) -> Int {
        WatchtowerAuditor.expiryWarningMonths(for: category) * 30
    }

    /// Watchtower warns about these without being asked, as long as the item has no
    /// reminder of its own.
    public static func isAutomatic(_ field: ItemField) -> Bool {
        [.date, .monthYear].contains(field.kind) && field.label.lowercased().contains("expir")
    }
}
