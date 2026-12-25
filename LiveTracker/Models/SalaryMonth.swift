import Foundation

/// One pay period's share of a month with a fixed salary.
///
/// The salary is earned over the month's planned hours: the hours of the
/// shifts that are scheduled, or the normal working time when the schedule
/// holds less than that. Whatever the hours, the month adds up to `due`.
struct SalaryMonthPart {
    /// The period's settings with hours that make each hour worth its share.
    let settings: PaySettings
    /// Gross salary for the days of the month this period covers.
    let due: Decimal
    let scheduledHours: Decimal
    let plannedHours: Decimal

    /// - Parameters:
    ///   - monthHours: Hours the user has entered for the month, used in place
    ///     of the normal working time.
    ///   - scheduledHours: Paid hours of the shifts inside an interval.
    init?(
        period: PaySettings,
        month: WorkMonth,
        monthHours: Decimal?,
        scheduledHours: (DateInterval) -> Double
    ) {
        let whole = month.interval
        let start = max(period.startRange, whole.start)
        let end = min(period.endRange, whole.end)
        guard period.payType == .monthly, start < end else { return nil }
        let covered = DateInterval(start: start, end: end)

        // Counted in days, as pay is when a salary changes within a month.
        let share = covered == whole ? 1 : Decimal(Self.days(in: covered)) / Decimal(Self.days(in: whole))
        guard share > 0 else { return nil }

        let workdays = Decimal(SwedishWorkdays.count(in: covered))
        let normalHours: Decimal
        if let monthHours {
            let allWorkdays = Decimal(max(1, SwedishWorkdays.count(in: whole)))
            normalHours = monthHours * workdays / allWorkdays
        } else {
            normalHours = workdays * SwedishWorkdays.hoursPerDay * period.employmentRate
        }

        let scheduled = Decimal(scheduledHours(covered))
        // A few days without workdays or shifts still need something to divide by.
        let planned = max(scheduled, normalHours) > 0
            ? max(scheduled, normalHours)
            : SwedishWorkdays.hoursPerDay

        var settings = period
        settings.expectedMonthlyHours = planned / share
        settings.recalculateRates(incomeYear: month.year)

        self.settings = settings
        self.due = period.monthlySalary * share
        self.scheduledHours = scheduled
        self.plannedHours = planned
    }

    /// The part of the salary that no scheduled shift earns, such as days off
    /// with pay or shifts that were never entered.
    var unscheduledPay: EarningsBreakdown {
        let gross = max(0, due * (1 - scheduledHours / plannedHours))
        let tax = gross * settings.withholdingRate
        return EarningsBreakdown(grossPay: gross, vacationPay: 0, estimatedWithheldTax: tax, netPay: gross - tax)
    }

    private static func days(in interval: DateInterval) -> Int {
        SwedishMarket.calendar.dateComponents([.day], from: interval.start, to: interval.end).day ?? 0
    }
}

/// Weekdays that are not public holidays, or the eves most people have off.
enum SwedishWorkdays {
    static let hoursPerDay: Decimal = 8

    static func count(in interval: DateInterval) -> Int {
        let calendar = SwedishMarket.calendar
        let firstYear = calendar.component(.year, from: interval.start)
        let lastYear = calendar.component(.year, from: interval.end)
        // New Year's Day belongs to the year before it.
        let holidays = ((firstYear - 1)...lastYear).map { HolidayDates(year: $0, calendar: calendar) }

        var count = 0
        var day = calendar.startOfDay(for: interval.start)
        while day < interval.end {
            // Noon, because Maundy Thursday only counts as a holiday at night.
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
            if !calendar.isDateInWeekend(noon),
               !holidays.contains(where: { $0.isTierA(date: noon) || $0.isTierB(date: noon) }) {
                count += 1
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return count
    }
}
