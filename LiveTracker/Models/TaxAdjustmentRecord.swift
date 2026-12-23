import Foundation
import SwiftData

/// A decision from Skatteverket (jämkning) to withhold a fixed share instead of
/// following the tax table. It counts from its first month until the end of
/// that year, or until a newer decision the same year.
nonisolated struct TaxAdjustment: Identifiable, Equatable, Sendable {
    let firstMonth: WorkMonth
    let rate: Decimal
    let lastMonth: WorkMonth

    var id: WorkMonth { firstMonth }

    func applies(in month: WorkMonth) -> Bool {
        (firstMonth.key...lastMonth.key).contains(month.key)
    }

    /// Decisions in order, each ending where the next one the same year starts.
    static func all(from rates: [WorkMonth: Decimal]) -> [TaxAdjustment] {
        let months = rates.keys.sorted { $0.key < $1.key }
        return months.enumerated().map { index, month in
            let next = months.dropFirst(index + 1).first
            let lastNumber = next?.year == month.year ? (next?.month ?? 13) - 1 : 12
            return TaxAdjustment(
                firstMonth: month,
                rate: rates[month] ?? 0,
                lastMonth: WorkMonth(year: month.year, month: lastNumber)
            )
        }
    }
}

/// Kept apart from pay periods, so a raise never affects a tax decision.
@Model
final class TaxAdjustmentRecord {
    @Attribute(.unique) var monthKey: Int
    var rate: Decimal

    init(month: WorkMonth, rate: Decimal) {
        monthKey = month.key
        self.rate = rate
    }
}
