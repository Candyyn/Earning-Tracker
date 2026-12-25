import Foundation
import Testing
@testable import LiveTracker

@MainActor
struct TaxRefundTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    @Test func earningsBreakdownReconcilesWithExistingNetEarnings() throws {
        var settings = PaySettings(
            hourlyRate: 180,
            startRange: .distantPast,
            endRange: .distantFuture
        )
        settings.recalculateRates()
        let calculator = EarningsCalculator(holidayService: MockHolidayService())
        let start = try #require(calendar.date(from: DateComponents(
            year: 2025, month: 6, day: 16, hour: 9
        )))
        let end = try #require(calendar.date(byAdding: .hour, value: 8, to: start))
        let shift = Shift(start: start, end: end)
        let provider: (Date) -> PaySettings? = { _ in settings }

        let existingNet = calculator.earningsForFullShift(
            shift,
            calendar: calendar,
            paySettingsProvider: provider
        )
        let breakdown = calculator.breakdownForFullShift(
            shift,
            calendar: calendar,
            paySettingsProvider: provider
        )

        #expect(breakdown.netPay == existingNet)
        #expect(breakdown.taxableGross - breakdown.estimatedWithheldTax == breakdown.netPay)
        #expect(breakdown.vacationPay == breakdown.grossPay * settings.vacationBonusRate)
    }

    @Test func forecastUsesOnlyPopulatedMonthsAndProducesOrderedRanges() throws {
        let monthly: [Int: EarningsBreakdown] = Dictionary(uniqueKeysWithValues: (1...10).map { month in
            (month, EarningsBreakdown(
                grossPay: 20_000,
                vacationPay: 2_500,
                estimatedWithheldTax: 6_750,
                netPay: 15_750
            ))
        })

        let forecast = try #require(TaxRefundCalculator().forecast(
            incomeYear: 2025,
            monthlyEarnings: monthly
        ))

        #expect(forecast.trackedMonthCount == 10)
        #expect(forecast.confidence == .high)
        #expect(forecast.estimatedFinalTax.lowerBound <= forecast.estimatedFinalTax.upperBound)
        #expect(forecast.estimatedBalance.lowerBound <= forecast.estimatedBalance.upperBound)
        #expect(forecast.earnings.netPay == 157_500)
    }

    @Test func annualTaxMatchesSkatteverket2026CalculationExamples() {
        let calculator = TaxRefundCalculator()

        #expect(calculator.estimatedAnnualTax(
            for: 28_000,
            incomeYear: 2026,
            combinedLocalTaxRate: 0.34
        ) == 2_062)
        #expect(calculator.estimatedAnnualTax(
            for: 55_000,
            incomeYear: 2026,
            combinedLocalTaxRate: 0.34
        ) == 4_445)
    }

    /// The worked examples in SKV 433 edition 37, the technical description of
    /// the 2027 tax tables.
    @Test func rulesFor2027MatchSkatteverketsCalculationExamples() {
        let rules = SwedishIncomeTaxRules.rules(for: 2027)
        let municipalTaxRate = Decimal.exact("0.3284")

        #expect(rules.generalDeduction(for: 120_000) == 37_500)
        #expect(rules.generalDeduction(for: 324_000) == 32_100)
        #expect(rules.stateIncomeTax(for: 695_000) == 6_940)
        #expect(rules.generalPensionFee(for: 181_200) == 12_700)
        #expect(rules.generalPensionFee(for: 900_000) == 48_900)
        #expect(rules.earnedIncomeTaxReduction(for: 200_000) == 1_200)
        #expect(rules.publicServiceFee(for: 100_000) == 1_000)
        #expect(rules.publicServiceFee(for: 175_000) == 1_229)
        #expect(rules.workIncomeTaxReduction(
            for: 90_000, generalDeduction: 31_500, municipalTaxRate: municipalTaxRate
        ) == 12_016)
        #expect(rules.workIncomeTaxReduction(
            for: 240_000, generalDeduction: 40_500, municipalTaxRate: municipalTaxRate
        ) == 26_050)

        #expect(SwedishIncomeTax.annualTax(
            grossEmploymentIncome: 28_000, incomeYear: 2027, municipalTaxRate: municipalTaxRate
        ) == 2_058)
        #expect(SwedishIncomeTax.annualTax(
            grossEmploymentIncome: 55_000, incomeYear: 2027, municipalTaxRate: municipalTaxRate
        ) == 4_441)
    }

    @Test func localTaxRateRangeProducesOrderedTaxAndBalanceRanges() throws {
        let month = EarningsBreakdown(
            grossPay: 100_000,
            vacationPay: 12_500,
            estimatedWithheldTax: 33_750,
            netPay: 78_750
        )
        let sparse = try #require(TaxRefundCalculator().forecast(
            incomeYear: 2025,
            monthlyEarnings: [1: month]
        ))
        let complete = try #require(TaxRefundCalculator().forecast(
            incomeYear: 2025,
            monthlyEarnings: Dictionary(uniqueKeysWithValues: (1...12).map { ($0, month) })
        ))

        #expect(sparse.confidence == .low)
        #expect(complete.confidence == .high)
        #expect(sparse.estimatedFinalTax.lowerBound < sparse.estimatedFinalTax.upperBound)
        #expect(complete.estimatedBalance.lowerBound <= complete.estimatedBalance.upperBound)
    }

    @Test func noTrackedEarningsProducesNoForecast() {
        #expect(TaxRefundCalculator().forecast(incomeYear: 2025, monthlyEarnings: [:]) == nil)
    }

    @Test func fractionalHoursKeepDecimalPrecisionUntilPresentation() throws {
        var settings = PaySettings(
            hourlyRate: 100,
            taxMode: .flat,
            taxRate: .exact("0.30"),
            startRange: .distantPast,
            endRange: .distantFuture
        )
        settings.recalculateRates()
        let calculator = EarningsCalculator(holidayService: MockHolidayService())
        let start = try #require(calendar.date(from: DateComponents(
            year: 2025, month: 6, day: 16, hour: 9
        )))
        let end = try #require(calendar.date(byAdding: .minute, value: 15, to: start))
        let shift = Shift(start: start, end: end)

        let earnings = calculator.earningsForFullShift(
            shift,
            calendar: calendar,
            paySettingsProvider: { _ in settings }
        )

        #expect(settings.dayRate == Decimal(string: "78.75"))
        #expect(earnings == Decimal(string: "19.6875"))
    }
}
