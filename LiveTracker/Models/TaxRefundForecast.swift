import Foundation

struct TaxRefundForecast: Equatable, Sendable {
    enum Confidence: Sendable {
        case low
        case medium
        case high

        var title: String {
            switch self {
            case .low: String(localized: "Låg säkerhet")
            case .medium: String(localized: "Medelhög säkerhet")
            case .high: String(localized: "Högre säkerhet")
            }
        }
    }

    let incomeYear: Int
    let earnings: EarningsBreakdown
    let trackedMonthCount: Int
    let estimatedFinalTax: ClosedRange<Decimal>
    let estimatedBalance: ClosedRange<Decimal>

    var midpointBalance: Decimal {
        (estimatedBalance.lowerBound + estimatedBalance.upperBound) / 2
    }

    var confidence: Confidence {
        switch trackedMonthCount {
        case 10...12: .high
        case 6...9: .medium
        default: .low
        }
    }
}

struct TaxRefundCalculator: Sendable {

    private let localTaxRateRange: ClosedRange<Decimal> = 0.32...0.36

    func forecast(
        incomeYear: Int,
        monthlyEarnings: [Int: EarningsBreakdown]
    ) -> TaxRefundForecast? {
        let populatedMonths = monthlyEarnings.filter { $0.value.taxableGross > 0 }
        guard !populatedMonths.isEmpty else { return nil }

        let earnings = populatedMonths.values.reduce(into: EarningsBreakdown()) { $0 += $1 }
        let lowerTax = estimatedAnnualTax(
            for: earnings.taxableGross,
            incomeYear: incomeYear,
            combinedLocalTaxRate: localTaxRateRange.lowerBound
        )
        let upperTax = estimatedAnnualTax(
            for: earnings.taxableGross,
            incomeYear: incomeYear,
            combinedLocalTaxRate: localTaxRateRange.upperBound
        )
        let finalTax = min(lowerTax, upperTax)...max(lowerTax, upperTax)

        return TaxRefundForecast(
            incomeYear: incomeYear,
            earnings: earnings,
            trackedMonthCount: populatedMonths.count,
            estimatedFinalTax: finalTax,
            estimatedBalance: (earnings.estimatedWithheldTax - finalTax.upperBound)...(earnings.estimatedWithheldTax - finalTax.lowerBound)
        )
    }

    /// `combinedLocalTaxRate` includes the burial and faith fee, as the
    /// published "total kommunalskatt" figures usually do.
    func estimatedAnnualTax(
        for grossEmploymentIncome: Decimal,
        incomeYear: Int,
        combinedLocalTaxRate: Decimal = .exact("0.34")
    ) -> Decimal {
        let burialAndFaithRate = SwedishIncomeTaxRules.rules(for: incomeYear).burialAndFaithFeeRate
        return SwedishIncomeTax.annualTax(
            grossEmploymentIncome: grossEmploymentIncome,
            incomeYear: incomeYear,
            municipalTaxRate: max(0, combinedLocalTaxRate - burialAndFaithRate)
        )
    }
}

/// Swedish tax on employment income for someone under 67 (66 before 2027) with no other
/// income, which is what Skatteverket's withholding tables (column 1) assume.
enum SwedishIncomeTax {
    static let supportedYears = 2025...2027

    static func hasRules(for incomeYear: Int) -> Bool {
        supportedYears.contains(incomeYear)
    }

    /// Final annual tax. `municipalTaxRate` is the municipal plus regional
    /// rate shown on the tax decision, excluding burial and church fees.
    static func annualTax(
        grossEmploymentIncome: Decimal,
        incomeYear: Int,
        municipalTaxRate: Decimal
    ) -> Decimal {
        let rules = SwedishIncomeTaxRules.rules(for: incomeYear)
        let annualIncome = max(0, grossEmploymentIncome).roundedDownToHundred()
        guard annualIncome > 0 else { return 0 }

        let generalDeduction = rules.generalDeduction(for: annualIncome)
        let taxableEarnedIncome = max(0, annualIncome - generalDeduction).roundedDownToHundred()
        guard taxableEarnedIncome > 0 else {
            return rules.generalPensionFee(for: annualIncome)
        }

        let burialAndFaithRate = rules.burialAndFaithFeeRate
        let municipalTaxRate = max(0, municipalTaxRate)
        let municipalTax = (taxableEarnedIncome * municipalTaxRate).roundedDownToWholeKrona()
        let burialAndFaithFee = (taxableEarnedIncome * burialAndFaithRate).roundedDownToWholeKrona()
        let stateTax = rules.stateIncomeTax(for: taxableEarnedIncome)
        let pensionFee = rules.generalPensionFee(for: annualIncome)
        let publicServiceFee = rules.publicServiceFee(for: taxableEarnedIncome)

        let pensionReduction = min(pensionFee, stateTax + municipalTax)
        let municipalTaxAfterPensionReduction = max(0, municipalTax - pensionReduction)
        let workReduction = min(
            rules.workIncomeTaxReduction(
                for: annualIncome,
                generalDeduction: generalDeduction,
                municipalTaxRate: municipalTaxRate
            ),
            municipalTaxAfterPensionReduction
        )
        let municipalTaxAfterWorkReduction = max(0, municipalTaxAfterPensionReduction - workReduction)
        let earnedIncomeReduction = min(
            rules.earnedIncomeTaxReduction(for: taxableEarnedIncome),
            municipalTaxAfterWorkReduction
        )

        let taxBeforeReductions = stateTax + municipalTax + burialAndFaithFee + pensionFee + publicServiceFee
        let reductions = pensionReduction + workReduction + earnedIncomeReduction
        return max(0, taxBeforeReductions - reductions).roundedDownToWholeKrona()
    }

    /// Share of a monthly salary withheld by the tax tables, derived the same
    /// way the tables are: the annual tax on twelve such months.
    static func withholdingRate(
        monthlyTaxableIncome: Decimal,
        incomeYear: Int,
        municipalTaxRate: Decimal
    ) -> Decimal {
        let annualIncome = monthlyTaxableIncome * 12
        guard annualIncome > 0 else { return 0 }
        let tax = annualTax(
            grossEmploymentIncome: annualIncome,
            incomeYear: incomeYear,
            municipalTaxRate: municipalTaxRate
        )
        return (tax / annualIncome).clamped(to: 0...1)
    }
}

struct SwedishIncomeTaxRules: Sendable {
    let priceBaseAmount: Decimal
    let incomeBaseAmount: Decimal
    let stateTaxThreshold: Decimal
    let workReductionUpperSlope: Decimal
    let workReductionCapMultiplier: Decimal
    let publicServiceFeeCapMultiplier: Decimal

    let burialAndFaithFeeRate: Decimal = .exact("0.0116")

    /// Years without published figures reuse the nearest known year; callers
    /// warn about that through `SwedishIncomeTax.hasRules(for:)`.
    static func rules(for incomeYear: Int) -> Self {
        // SKV 433 edition 37: only the base amounts and the threshold changed.
        if incomeYear >= 2027 {
            return Self(
                priceBaseAmount: 59_600,
                incomeBaseAmount: 86_600,
                stateTaxThreshold: 660_300,
                workReductionUpperSlope: .exact("0.251"),
                workReductionCapMultiplier: .exact("3.027"),
                publicServiceFeeCapMultiplier: .exact("1.42")
            )
        }

        if incomeYear == 2026 {
            return Self(
                priceBaseAmount: 59_200,
                incomeBaseAmount: 83_400,
                stateTaxThreshold: 643_000,
                workReductionUpperSlope: .exact("0.251"),
                workReductionCapMultiplier: .exact("3.027"),
                publicServiceFeeCapMultiplier: .exact("1.42")
            )
        }

        return Self(
            priceBaseAmount: 58_800,
            incomeBaseAmount: 80_600,
            stateTaxThreshold: 625_800,
            workReductionUpperSlope: .exact("0.199"),
            workReductionCapMultiplier: .exact("2.776"),
            publicServiceFeeCapMultiplier: .exact("1.55")
        )
    }

    func generalDeduction(for annualIncome: Decimal) -> Decimal {
        let rawDeduction: Decimal
        if annualIncome <= priceBaseAmount * .exact("0.99") {
            rawDeduction = priceBaseAmount * .exact("0.423")
        } else if annualIncome <= priceBaseAmount * .exact("2.72") {
            rawDeduction = priceBaseAmount * .exact("0.423") + (annualIncome - priceBaseAmount * .exact("0.99")) * .exact("0.20")
        } else if annualIncome <= priceBaseAmount * .exact("3.11") {
            rawDeduction = priceBaseAmount * .exact("0.77")
        } else if annualIncome <= priceBaseAmount * .exact("7.88") {
            rawDeduction = priceBaseAmount * .exact("0.77") - (annualIncome - priceBaseAmount * .exact("3.11")) * .exact("0.10")
        } else {
            rawDeduction = priceBaseAmount * .exact("0.293")
        }

        return min(annualIncome, rawDeduction.roundedUpToHundred())
    }

    func stateIncomeTax(for taxableEarnedIncome: Decimal) -> Decimal {
        guard taxableEarnedIncome > stateTaxThreshold else { return 0 }
        return ((taxableEarnedIncome - stateTaxThreshold) * .exact("0.20")).roundedDownToWholeKrona()
    }

    func generalPensionFee(for annualIncome: Decimal) -> Decimal {
        guard annualIncome >= priceBaseAmount * .exact("0.423") else { return 0 }

        let cappedIncome = min(annualIncome, incomeBaseAmount * .exact("8.07"))
        return (cappedIncome * .exact("0.07")).roundedToNearestHundredHalfDown()
    }

    func workIncomeTaxReduction(
        for annualIncome: Decimal,
        generalDeduction: Decimal,
        municipalTaxRate: Decimal
    ) -> Decimal {
        let workIncome = annualIncome.roundedDownToHundred()
        let reductionBase: Decimal
        if workIncome <= priceBaseAmount * .exact("0.91") {
            reductionBase = workIncome - generalDeduction
        } else if workIncome <= priceBaseAmount * .exact("3.24") {
            reductionBase = priceBaseAmount * .exact("0.91")
                + (workIncome - priceBaseAmount * .exact("0.91")) * .exact("0.3874")
                - generalDeduction
        } else if workIncome <= priceBaseAmount * .exact("8.08") {
            reductionBase = priceBaseAmount * .exact("1.813")
                + (workIncome - priceBaseAmount * .exact("3.24")) * workReductionUpperSlope
                - generalDeduction
        } else {
            reductionBase = priceBaseAmount * workReductionCapMultiplier - generalDeduction
        }

        return max(0, reductionBase * municipalTaxRate).roundedDownToWholeKrona()
    }

    func earnedIncomeTaxReduction(for taxableEarnedIncome: Decimal) -> Decimal {
        if taxableEarnedIncome <= 40_000 {
            return 0
        } else if taxableEarnedIncome <= 240_000 {
            return ((taxableEarnedIncome - 40_000) * .exact("0.0075")).roundedDownToWholeKrona()
        } else {
            return 1_500
        }
    }

    func publicServiceFee(for taxableEarnedIncome: Decimal) -> Decimal {
        min(taxableEarnedIncome * .exact("0.01"), incomeBaseAmount * publicServiceFeeCapMultiplier * .exact("0.01"))
            .roundedDownToWholeKrona()
    }
}

private extension Decimal {
    func roundedUpToHundred() -> Decimal {
        (self / 100).rounded(scale: 0, mode: .up) * 100
    }

    func roundedDownToHundred() -> Decimal {
        (self / 100).rounded(scale: 0, mode: .down) * 100
    }

    func roundedDownToWholeKrona() -> Decimal {
        rounded(scale: 0, mode: .down)
    }

    func roundedToNearestHundredHalfDown() -> Decimal {
        let lower = roundedDownToHundred()
        let remainder = self - lower
        return remainder > 50 ? lower + 100 : lower
    }

    func rounded(scale: Int, mode: NSDecimalNumber.RoundingMode) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, mode)
        return result
    }
}
