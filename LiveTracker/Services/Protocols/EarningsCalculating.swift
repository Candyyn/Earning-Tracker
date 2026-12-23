import Foundation

protocol EarningsCalculating {
    func earningsForFullShift(_ shift: Shift, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> Decimal
    func breakdownForFullShift(_ shift: Shift, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> EarningsBreakdown
    func earningsForActiveShift(_ shift: Shift, now: Date, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> Decimal
    func breakdown(for shift: Shift, workedUntil: Date, within interval: DateInterval?, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> EarningsBreakdown
    func workSegments(for shift: Shift, workedUntil: Date) -> [WorkSegment]
    func breakdownForSegment(from start: Date, to end: Date, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> EarningsBreakdown
    func nextRateBoundary(after date: Date, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> Date
    func currentType(for date: Date, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> ShiftType
    func hourlyRate(for date: Date, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> Decimal
}
