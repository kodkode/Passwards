import Foundation
import GRDB

/// Dates from files and other devices. One far out of range (say, milliseconds taken
/// for seconds) would be stored as text that can't be read back.
enum StoredDate {
    private static let range = Date(timeIntervalSince1970: 0)...Date(timeIntervalSince1970: 4_102_444_800) // 1970 to 2100

    /// nil when the date can't be right.
    static func checked(_ date: Date?) -> Date? {
        date.flatMap { range.contains($0) ? $0 : nil }
    }

    /// Seconds or milliseconds since 1970.
    static func fromTimestamp(_ number: Double) -> Date? {
        guard number > 0 else { return nil }
        return checked(Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number))
    }

    /// Reads a date that an earlier version stored unchecked as a very old one, so it
    /// can't keep every other row from loading.
    static func reading(column: String) -> DatabaseDateDecodingStrategy {
        .custom { Date.fromDatabaseValue($0) ?? (column == "trashedAt" ? Date() : Date(timeIntervalSince1970: 0)) }
    }
}
