import Foundation

/// Stored dates are calendar days ("2027-05-01"), not moments, so they read the same
/// in every time zone. Converts them for a date picker, which works with moments.
public enum DateValue {
    /// Noon on that day: the start of a day doesn't exist everywhere when the clocks change.
    public static func date(from value: String, timeZone: TimeZone = .current) -> Date? {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2], year > 0 else { return nil }
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        let calendar = calendar(timeZone)
        // Without this February 30 would become March 2.
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }

    public static func string(from date: Date, timeZone: TimeZone = .current) -> String {
        let day = calendar(timeZone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// Stored values are Gregorian whatever calendar the Mac uses.
    public static func calendar(_ timeZone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

/// A stored month ("2027-05").
public struct MonthYear: Equatable, Sendable {
    public var year: Int
    public var month: Int

    public init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    /// Also reads what people typed when this was a text field: "05/2027" and "5/27".
    public init?(_ value: String) {
        let parts = value.split(whereSeparator: { "-/. ".contains($0) }).map { Int($0) }
        guard parts.count == 2, let first = parts[0], let second = parts[1] else { return nil }
        let (year, month) = first > 12 ? (first, second) : (second, first)
        guard (1...12).contains(month), (0...9999).contains(year) else { return nil }
        self.init(year: year < 100 ? year + 2000 : year, month: month)
    }

    public init(_ date: Date, timeZone: TimeZone = .current) {
        let calendar = DateValue.calendar(timeZone)
        self.init(year: calendar.component(.year, from: date), month: calendar.component(.month, from: date))
    }

    public var value: String { String(format: "%04d-%02d", year, month) }
}
