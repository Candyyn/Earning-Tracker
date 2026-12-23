import Foundation

struct WorkSegment: Equatable {
    let start: Date
    let end: Date

    var duration: TimeInterval {
        end.timeIntervalSince(start)
    }
}

struct EarningsBreakdown: Equatable, Sendable {
    var grossPay: Decimal = 0
    var vacationPay: Decimal = 0
    var estimatedWithheldTax: Decimal = 0
    var netPay: Decimal = 0

    var taxableGross: Decimal { grossPay + vacationPay }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(
            grossPay: lhs.grossPay + rhs.grossPay,
            vacationPay: lhs.vacationPay + rhs.vacationPay,
            estimatedWithheldTax: lhs.estimatedWithheldTax + rhs.estimatedWithheldTax,
            netPay: lhs.netPay + rhs.netPay
        )
    }

    static func += (lhs: inout Self, rhs: Self) {
        lhs = lhs + rhs
    }
}

struct HoursByShiftType: Equatable {
    var day: Double = 0
    var evening: Double = 0
    var night: Double = 0
    var weekend: Double = 0
    var holiday: Double = 0
    var holidayMajor: Double = 0

    var total: Double {
        day + evening + night + weekend + holiday + holidayMajor
    }

    mutating func add(hours: Double, for type: ShiftType) {
        switch type {
        case .day: day += hours
        case .evening: evening += hours
        case .night: night += hours
        case .weekend: weekend += hours
        case .holiday: holiday += hours
        case .holidayMajor: holidayMajor += hours
        }
    }
}

final class EarningsCalculator: EarningsCalculating {
    private let holidayService: HolidayProviding
    
    init(holidayService: HolidayProviding) {
        self.holidayService = holidayService
    }
    
    func earningsForFullShift(_ shift: Shift, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> Decimal {
        breakdownForFullShift(shift, calendar: calendar, paySettingsProvider: paySettingsProvider).netPay
    }

    func earningsForActiveShift(_ shift: Shift, now: Date, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> Decimal {
        breakdown(for: shift, workedUntil: now, within: nil, calendar: calendar, paySettingsProvider: paySettingsProvider).netPay
    }

    func workSegments(for shift: Shift, workedUntil: Date) -> [WorkSegment] {
        let effectiveEnd = min(max(workedUntil, shift.start), shift.end)
        guard shift.start < effectiveEnd else { return [] }

        if let bStart = shift.breakStart,
           let bEnd = shift.breakEnd,
           bStart < bEnd,
           !shift.breakPaid {
            var segments: [WorkSegment] = []
            let breakStart = min(max(bStart, shift.start), effectiveEnd)
            let breakEnd = min(max(bEnd, shift.start), effectiveEnd)

            if shift.start < breakStart {
                segments.append(WorkSegment(start: shift.start, end: breakStart))
            }
            if breakEnd < effectiveEnd {
                segments.append(WorkSegment(start: breakEnd, end: effectiveEnd))
            }
            return segments.filter { $0.start < $0.end }
        }
        return [WorkSegment(start: shift.start, end: effectiveEnd)]
    }

    /// Earnings for the part of a shift worked before `workedUntil` that falls
    /// inside `interval`. Hours count toward the month they were worked in,
    /// so a night shift crossing into a new month is split between them.
    func breakdown(
        for shift: Shift,
        workedUntil: Date,
        within interval: DateInterval?,
        calendar: Calendar,
        paySettingsProvider: (Date) -> PaySettings?
    ) -> EarningsBreakdown {
        workSegments(for: shift, workedUntil: workedUntil).reduce(into: EarningsBreakdown()) { total, segment in
            let start = interval.map { max(segment.start, $0.start) } ?? segment.start
            let end = interval.map { min(segment.end, $0.end) } ?? segment.end
            guard start < end else { return }
            total += breakdownForSegment(
                from: start,
                to: end,
                calendar: calendar,
                paySettingsProvider: paySettingsProvider
            )
        }
    }

    /// The next time the hourly rate may change: a new OB window, a public
    /// holiday, another month or another pay period.
    func nextRateBoundary(after date: Date, calendar: Calendar, paySettingsProvider: (Date) -> PaySettings?) -> Date {
        let settings = paySettingsProvider(date)
        let year = calendar.component(.year, from: date)
        let holidayBoundaries = holidayDates(around: year, calendar: calendar).flatMap(\.allBoundaries)

        var boundary = (settings?.obWindows ?? .standard)
            .nextBoundary(after: date, calendar: calendar, holidayBoundaries: holidayBoundaries)
        // Each month can have its own hours, which changes the rate.
        boundary = min(boundary, WorkMonth(containing: date).next.start)
        // A new pay period (e.g. a raise) can start mid-shift.
        if let periodEnd = settings?.endRange, periodEnd > date {
            return min(boundary, periodEnd)
        }
        return boundary
    }

    func breakdownForFullShift(
        _ shift: Shift,
        calendar: Calendar,
        paySettingsProvider: (Date) -> PaySettings?
    ) -> EarningsBreakdown {
        breakdown(for: shift, workedUntil: shift.end, within: nil, calendar: calendar, paySettingsProvider: paySettingsProvider)
    }

    func breakdownForSegment(
        from start: Date,
        to end: Date,
        calendar: Calendar,
        paySettingsProvider: (Date) -> PaySettings?
    ) -> EarningsBreakdown {
        guard start < end else { return EarningsBreakdown() }

        var result = EarningsBreakdown()
        var currentTime = start

        while currentTime < end {
            let settings = paySettingsProvider(currentTime)
            let segmentEnd = min(
                end,
                nextRateBoundary(after: currentTime, calendar: calendar, paySettingsProvider: paySettingsProvider)
            )
            let hours = segmentEnd.timeIntervalSince(currentTime) / 3600

            if let settings {
                let type = currentType(for: currentTime, calendar: calendar, paySettingsProvider: paySettingsProvider)
                let rate = settings.rateBreakdown(for: type)
                result.grossPay += rate.grossPay.multiplied(by: hours)
                result.vacationPay += rate.vacationPay.multiplied(by: hours)
                result.estimatedWithheldTax += rate.estimatedWithheldTax.multiplied(by: hours)
                result.netPay += rate.netPay.multiplied(by: hours)
            }

            currentTime = segmentEnd
        }
        return result
    }
    
    func hourlyRate(for date: Date, calendar: Calendar = SwedishMarket.calendar, paySettingsProvider: (Date) -> PaySettings?) -> Decimal {
        guard let selectedPay = paySettingsProvider(date) else { return 0 }

        return selectedPay.netRate(for: currentType(for: date, calendar: calendar, paySettingsProvider: paySettingsProvider))
    }
    
    func currentType(for date: Date, calendar: Calendar = SwedishMarket.calendar, paySettingsProvider: (Date) -> PaySettings?) -> ShiftType {
        let year = calendar.component(.year, from: date)
        let holidays = holidayDates(around: year, calendar: calendar)
        return (paySettingsProvider(date)?.obWindows ?? .standard)
            .shiftType(for: date, calendar: calendar, holidays: holidays)
    }

    private func holidayDates(around year: Int, calendar: Calendar) -> [HolidayDates] {
        [year - 1, year, year + 1].map {
            holidayService.cachedHolidays(for: $0, calendar: calendar)
        }
    }
}
