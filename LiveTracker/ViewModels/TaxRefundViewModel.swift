import Foundation
import Observation

@Observable
@MainActor
final class TaxRefundViewModel {
    private let earningsViewModel: EarningsViewModel
    private let calculator: TaxRefundCalculator
    private let calendar: Calendar
    private let now: Date

    var selectedIncomeYear: Int
    private(set) var forecast: TaxRefundForecast?
    var errorMessage: String?

    init(
        earningsViewModel: EarningsViewModel,
        calculator: TaxRefundCalculator = TaxRefundCalculator(),
        calendar: Calendar = SwedishMarket.calendar,
        now: Date = .now
    ) {
        self.earningsViewModel = earningsViewModel
        self.calculator = calculator
        self.calendar = calendar
        self.now = now
        let currentYear = calendar.component(.year, from: now)
        // Opened from the current month's earnings, so it starts on the same year.
        self.selectedIncomeYear = Self.supportedIncomeYears(currentYear: currentYear).first ?? currentYear
    }

    var availableIncomeYears: [Int] {
        let currentYear = calendar.component(.year, from: .now)
        return Self.supportedIncomeYears(currentYear: currentYear)
    }

    func load() {
        do {
            forecast = try makeForecast(for: selectedIncomeYear)
            errorMessage = nil
        } catch {
            forecast = nil
            errorMessage = String(localized: "Skatteuppskattningen kunde inte beräknas: \(error.localizedDescription)")
        }
    }

    private func makeForecast(for year: Int) throws -> TaxRefundForecast? {
        guard let yearStart = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let yearEnd = calendar.date(byAdding: .year, value: 1, to: yearStart) else {
            throw CocoaError(.coderInvalidValue)
        }

        let shifts = try earningsViewModel.shifts(from: yearStart, to: yearEnd)
        let provider: (Date) -> PaySettings? = { [weak earningsViewModel] date in
            earningsViewModel?.settingsVM.paySettings(for: date)
        }
        var monthlyEarnings: [Int: EarningsBreakdown] = [:]

        for shift in shifts {
            for segment in earningsViewModel.calculator.workSegments(for: shift, workedUntil: shift.end) {
                let clippedStart = max(segment.start, yearStart)
                let clippedEnd = min(segment.end, yearEnd)
                guard clippedStart < clippedEnd else { continue }

                let month = calendar.component(.month, from: clippedStart)
                let breakdown = earningsViewModel.calculator.breakdownForSegment(
                    from: clippedStart,
                    to: clippedEnd,
                    calendar: calendar,
                    paySettingsProvider: provider
                )
                monthlyEarnings[month, default: EarningsBreakdown()] += breakdown
            }
        }

        // A salary is paid every month from the first shift until now, also in
        // months off, and in later months that have shifts.
        if let firstShift = try earningsViewModel.shiftRepository.firstShift() {
            let first = WorkMonth(containing: firstShift.start).key
            let current = WorkMonth(containing: now).key
            for number in 1...12 {
                let month = WorkMonth(year: year, month: number)
                guard (first...max(first, current)).contains(month.key) || monthlyEarnings[number] != nil else { continue }
                let salary = earningsViewModel.settingsVM.unscheduledSalary(in: month)
                guard salary.grossPay > 0 else { continue }
                monthlyEarnings[number, default: EarningsBreakdown()] += salary
            }
        }

        return calculator.forecast(incomeYear: year, monthlyEarnings: monthlyEarnings)
    }

    /// Every year from the first one with tax rules up to the current year.
    /// Years without published rules stay selectable but are flagged.
    private static func supportedIncomeYears(currentYear: Int) -> [Int] {
        let first = SwedishIncomeTax.supportedYears.lowerBound
        guard currentYear >= first else { return [] }
        return Array((first...currentYear).reversed())
    }

    /// True when the selected year's tax figures are not in the app yet and
    /// the nearest known year's figures are used instead.
    var usesFallbackTaxRules: Bool {
        !SwedishIncomeTax.hasRules(for: selectedIncomeYear)
    }
}
