import Foundation
import SwiftData

/// A calendar month in Swedish time, such as June 2026.
nonisolated struct WorkMonth: Hashable, Sendable {
    let year: Int
    let month: Int

    init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    init(containing date: Date) {
        let parts = SwedishMarket.calendar.dateComponents([.year, .month], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1)
    }

    /// Sortable storage key, e.g. 202606.
    var key: Int { year * 100 + month }

    init(key: Int) {
        self.init(year: key / 100, month: key % 100)
    }

    var start: Date {
        SwedishMarket.calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? .distantPast
    }

    var next: WorkMonth {
        month == 12 ? WorkMonth(year: year + 1, month: 1) : WorkMonth(year: year, month: month + 1)
    }

    var interval: DateInterval {
        DateInterval(start: start, end: next.start)
    }
}

/// Working hours for one month that differ from the pay period's usual hours.
/// Kept apart from pay periods, so changing those never loses the hours.
@Model
final class MonthHoursRecord {
    @Attribute(.unique) var monthKey: Int
    var hours: Decimal

    init(month: WorkMonth, hours: Decimal) {
        monthKey = month.key
        self.hours = hours
    }
}
