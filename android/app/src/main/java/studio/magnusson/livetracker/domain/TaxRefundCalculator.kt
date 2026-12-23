package studio.magnusson.livetracker.domain

enum class ForecastConfidence { LOW, MEDIUM, HIGH }

data class TaxRefundForecast(
    val incomeYear: Int,
    val earnings: EarningsBreakdown,
    val trackedMonthCount: Int,
    val estimatedFinalTax: ClosedFloatingPointRange<Double>,
    val estimatedBalance: ClosedFloatingPointRange<Double>,
) {
    val midpointBalance get() = (estimatedBalance.start + estimatedBalance.endInclusive) / 2.0
    val confidence get() = when (trackedMonthCount) {
        in 10..12 -> ForecastConfidence.HIGH
        in 6..9 -> ForecastConfidence.MEDIUM
        else -> ForecastConfidence.LOW
    }
}

class TaxRefundCalculator {
    private val localTaxRateRange = 0.32..0.36

    fun forecast(incomeYear: Int, monthlyEarnings: Map<Int, EarningsBreakdown>): TaxRefundForecast? {
        val populated = monthlyEarnings.filterValues { it.taxableGross > 0.0 }
        if (populated.isEmpty()) return null
        val earnings = populated.values.fold(EarningsBreakdown(), EarningsBreakdown::plus)
        val lower = estimatedAnnualTax(earnings.taxableGross, incomeYear, localTaxRateRange.start)
        val upper = estimatedAnnualTax(earnings.taxableGross, incomeYear, localTaxRateRange.endInclusive)
        val finalTax = minOf(lower, upper)..maxOf(lower, upper)
        return TaxRefundForecast(
            incomeYear,
            earnings,
            populated.size,
            finalTax,
            (earnings.estimatedWithheldTax - finalTax.endInclusive)..(earnings.estimatedWithheldTax - finalTax.start),
        )
    }

    /** [combinedLocalTaxRate] includes the burial and faith fee, as published "total kommunalskatt" figures usually do. */
    fun estimatedAnnualTax(grossEmploymentIncome: Double, incomeYear: Int, combinedLocalTaxRate: Double = 0.34): Double {
        val burialAndFaith = SwedishIncomeTaxRules.forYear(incomeYear).burialAndFaithFeeRate
        val municipal = (java.math.BigDecimal.valueOf(combinedLocalTaxRate) - burialAndFaith).max(java.math.BigDecimal.ZERO)
        return SwedishIncomeTax.annualTax(
            java.math.BigDecimal.valueOf(grossEmploymentIncome),
            incomeYear,
            municipal,
        ).toDouble()
    }
}
