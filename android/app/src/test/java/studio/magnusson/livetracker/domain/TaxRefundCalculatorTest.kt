package studio.magnusson.livetracker.domain

import org.junit.Assert.*
import org.junit.Test
import studio.magnusson.livetracker.data.OBProfile
import studio.magnusson.livetracker.data.PayPeriodEntity
import studio.magnusson.livetracker.data.ShiftType
import studio.magnusson.livetracker.data.TaxMode
import java.math.BigDecimal

class TaxRefundCalculatorTest {
    private val calculator = TaxRefundCalculator()

    @Test fun populatedMonthsProduceOrderedRanges() {
        val monthly = (1..10).associateWith { EarningsBreakdown(20_000.0, 2_500.0, 6_750.0, 15_750.0) }
        val forecast = requireNotNull(calculator.forecast(2025, monthly))
        assertEquals(10, forecast.trackedMonthCount)
        assertEquals(ForecastConfidence.HIGH, forecast.confidence)
        assertTrue(forecast.estimatedFinalTax.start <= forecast.estimatedFinalTax.endInclusive)
        assertTrue(forecast.estimatedBalance.start <= forecast.estimatedBalance.endInclusive)
        assertEquals(157_500.0, forecast.earnings.netPay, .001)
    }

    /** Same figures as the iOS test, from Skatteverket's 2026 calculation examples. */
    @Test fun annualTaxMatchesSkatteverket2026Examples() {
        assertEquals(2_062.0, calculator.estimatedAnnualTax(28_000.0, 2026, 0.34), 0.0)
        assertEquals(4_445.0, calculator.estimatedAnnualTax(55_000.0, 2026, 0.34), 0.0)
    }

    @Test fun missingMonthsReduceConfidence() {
        val month = EarningsBreakdown(100_000.0, 12_500.0, 33_750.0, 78_750.0)
        val sparse = requireNotNull(calculator.forecast(2025, mapOf(1 to month)))
        val complete = requireNotNull(calculator.forecast(2025, (1..12).associateWith { month }))
        assertEquals(ForecastConfidence.LOW, sparse.confidence)
        assertEquals(ForecastConfidence.HIGH, complete.confidence)
        assertTrue(sparse.estimatedFinalTax.start < sparse.estimatedFinalTax.endInclusive)
        assertTrue(complete.estimatedBalance.start <= complete.estimatedBalance.endInclusive)
    }

    @Test fun noTrackedEarningsProducesNoForecast() = assertNull(calculator.forecast(2025, emptyMap()))

    @Test fun tableWithholdingUsesAnnualTaxOnTwelveMonths() {
        val period = PayPeriodEntity(grossHourlyRate = 180.0, effectiveStartEpochMillis = 0, effectiveEndEpochMillis = 1)
        val monthly = 180.0 * 1.125 * 160.0
        val annualTax = SwedishIncomeTax.annualTax(BigDecimal.valueOf(monthly * 12), 2026, BigDecimal.valueOf(0.3241)).toDouble()
        val rate = period.withholdingRate(2026)
        assertEquals(TaxMode.TABLE, period.taxMode)
        assertEquals(annualTax / (monthly * 12), rate, 1e-9)
        assertTrue(rate > 0.15 && rate < 0.30)
    }

    @Test fun partTimeIsWithheldLessThanFullTime() {
        val full = PayPeriodEntity(grossHourlyRate = 180.0, effectiveStartEpochMillis = 0, effectiveEndEpochMillis = 1)
        val part = full.copy(expectedMonthlyHours = 60.0)
        assertTrue(part.withholdingRate(2026) < full.withholdingRate(2026))
    }

    @Test fun customOBReplacesFormula() {
        val period = PayPeriodEntity(
            grossHourlyRate = 150.0, effectiveStartEpochMillis = 0, effectiveEndEpochMillis = 1, taxMode = TaxMode.FLAT,
            obProfile = OBProfile.CUSTOM, customObEvening = 25.0,
        )
        assertEquals(175.0, period.grossRate(ShiftType.EVENING), 0.0)
        assertEquals(175.0 * 1.125 * 0.7, period.rate(ShiftType.EVENING), 1e-9)
        assertEquals(150.0, period.grossRate(ShiftType.DAY), 0.0)
    }
}
