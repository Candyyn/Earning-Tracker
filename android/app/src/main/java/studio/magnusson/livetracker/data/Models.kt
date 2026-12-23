package studio.magnusson.livetracker.data

import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import studio.magnusson.livetracker.domain.SwedishIncomeTax
import studio.magnusson.livetracker.domain.SwedishMarket
import java.time.Instant
import java.util.UUID

enum class ShiftType { DAY, EVENING, NIGHT, WEEKEND, HOLIDAY, HOLIDAY_MAJOR }

@Entity(tableName = "shifts")
data class ShiftEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val startEpochMillis: Long,
    val endEpochMillis: Long,
    val breakStartEpochMillis: Long? = null,
    val breakEndEpochMillis: Long? = null,
    val breakPaid: Boolean = false,
    val calendarEventId: String? = null,
    val calendarSyncIdentifier: String? = null,
    /** The type with the standard OB hours; the UI uses `MainViewModel.dominantType`, which follows the settings. */
    val dominantShiftType: ShiftType = ShiftType.DAY,
) {
    val start: Instant get() = Instant.ofEpochMilli(startEpochMillis)
    val end: Instant get() = Instant.ofEpochMilli(endEpochMillis)

    fun workedDuration(until: Instant = end): java.time.Duration {
        val effectiveEnd = minOf(until, end)
        if (!start.isBefore(effectiveEnd)) return java.time.Duration.ZERO
        val total = java.time.Duration.between(start, effectiveEnd)
        if (breakPaid || breakStartEpochMillis == null || breakEndEpochMillis == null ||
            breakStartEpochMillis >= breakEndEpochMillis
        ) return total
        val breakStart = Instant.ofEpochMilli(breakStartEpochMillis).coerceIn(start, effectiveEnd)
        val breakEnd = Instant.ofEpochMilli(breakEndEpochMillis).coerceIn(start, effectiveEnd)
        return total.minus(java.time.Duration.between(breakStart, breakEnd))
    }
}

private fun Instant.coerceIn(min: Instant, max: Instant) = when {
    this < min -> min
    this > max -> max
    else -> this
}

enum class TaxMode {
    /** Skatteverket's tables (column 1) for the municipal tax rate, as for a main employer. */
    TABLE,
    /** A fixed percentage, e.g. 30 % on a side job (sidoinkomst) or after jämkning. */
    FLAT,
}

enum class OBProfile {
    /** Monthly salary (hourly × 160) divided by 600 / 400 / 300 / 300 / 150. */
    MONTHLY_SALARY_DIVISORS,
    /** Kronor per hour from the user's own agreement or payslip. */
    CUSTOM,
}

/** OB supplements in kronor per hour, before vacation pay and tax. */
data class OBSupplements(
    val evening: Double = 0.0,
    val night: Double = 0.0,
    val weekend: Double = 0.0,
    val holiday: Double = 0.0,
    val holidayMajor: Double = 0.0,
) {
    operator fun get(type: ShiftType) = when (type) {
        ShiftType.DAY -> 0.0
        ShiftType.EVENING -> evening
        ShiftType.NIGHT -> night
        ShiftType.WEEKEND -> weekend
        ShiftType.HOLIDAY -> holiday
        ShiftType.HOLIDAY_MAJOR -> holidayMajor
    }

    fun with(type: ShiftType, amount: Double) = when (type) {
        ShiftType.DAY -> this
        ShiftType.EVENING -> copy(evening = amount)
        ShiftType.NIGHT -> copy(night = amount)
        ShiftType.WEEKEND -> copy(weekend = amount)
        ShiftType.HOLIDAY -> copy(holiday = amount)
        ShiftType.HOLIDAY_MAJOR -> copy(holidayMajor = amount)
    }

    /** Amounts rounded to whole öre, for showing and editing. */
    fun rounded() = OBSupplements(
        evening.roundOre(), night.roundOre(), weekend.roundOre(), holiday.roundOre(), holidayMajor.roundOre(),
    )
}

private fun Double.roundOre() = java.math.BigDecimal.valueOf(this).setScale(2, java.math.RoundingMode.HALF_UP).toDouble()

@Entity(
    tableName = "pay_periods",
    indices = [Index(value = ["effectiveStartEpochMillis"], unique = true)]
)
data class PayPeriodEntity(
    @PrimaryKey val id: String = UUID.randomUUID().toString(),
    val grossHourlyRate: Double,
    val effectiveStartEpochMillis: Long,
    val effectiveEndEpochMillis: Long,
    val vacationBonusRate: Double = DEFAULT_VACATION_BONUS_RATE,
    val taxMode: TaxMode = TaxMode.TABLE,
    /** Used when [taxMode] is [TaxMode.FLAT]. */
    val taxRate: Double = DEFAULT_TAX_RATE,
    /** Municipal plus regional rate from the tax decision, used by [TaxMode.TABLE]. */
    val municipalTaxRate: Double = DEFAULT_MUNICIPAL_TAX_RATE,
    /** Typical hours per month; sets the income level the tax table applies. */
    val expectedMonthlyHours: Double = STANDARD_HOURS_PER_MONTH,
    val obProfile: OBProfile = OBProfile.MONTHLY_SALARY_DIVISORS,
    val customObEvening: Double = 0.0,
    val customObNight: Double = 0.0,
    val customObWeekend: Double = 0.0,
    val customObHoliday: Double = 0.0,
    val customObHolidayMajor: Double = 0.0,
    /** When the OB rates apply; see [OBWindows]. */
    val obDayStart: Int = 480,
    val obEveningStart: Int = 1080,
    val obNightStart: Int = 0,
    val obWeekendStart: Int = 7200,
    val obWeekendEnd: Int = 10080,
) {
    init {
        require(effectiveStartEpochMillis < effectiveEndEpochMillis) { "Pay period must have a positive range" }
    }

    val effectiveStart: Instant get() = Instant.ofEpochMilli(effectiveStartEpochMillis)
    val effectiveEnd: Instant get() = Instant.ofEpochMilli(effectiveEndEpochMillis)

    fun contains(instant: Instant) = !instant.isBefore(effectiveStart) && instant.isBefore(effectiveEnd)

    val customOB: OBSupplements
        get() = OBSupplements(customObEvening, customObNight, customObWeekend, customObHoliday, customObHolidayMajor)

    fun withCustomOB(ob: OBSupplements) = copy(
        customObEvening = ob.evening,
        customObNight = ob.night,
        customObWeekend = ob.weekend,
        customObHoliday = ob.holiday,
        customObHolidayMajor = ob.holidayMajor,
    )

    /**
     * Switches OB rules. A custom profile starts from the formula's amounts, so
     * switching does not drop earnings to zero before the user has typed.
     */
    fun withOBProfile(profile: OBProfile): PayPeriodEntity {
        val startsCustom = profile == OBProfile.CUSTOM && obProfile != OBProfile.CUSTOM && customOB == OBSupplements()
        val seeded = if (startsCustom) withCustomOB(standardOB.rounded()) else this
        return seeded.copy(obProfile = profile)
    }

    val obWindows: OBWindows
        get() = OBWindows(obDayStart, obEveningStart, obNightStart, obWeekendStart, obWeekendEnd)

    fun withOBWindows(windows: OBWindows) = copy(
        obDayStart = windows.dayStart,
        obEveningStart = windows.eveningStart,
        obNightStart = windows.nightStart,
        obWeekendStart = windows.weekendStart,
        obWeekendEnd = windows.weekendEnd,
    )

    private val hasWage get() = grossHourlyRate.isFinite() && grossHourlyRate > 0

    /** Supplements from the monthly-salary formula for the current hourly rate. */
    val standardOB: OBSupplements
        get() {
            val monthly = grossHourlyRate * STANDARD_HOURS_PER_MONTH
            return OBSupplements(monthly / 600.0, monthly / 400.0, monthly / 300.0, monthly / 300.0, monthly / 150.0)
        }

    val activeOB: OBSupplements
        get() = when (obProfile) {
            OBProfile.MONTHLY_SALARY_DIVISORS -> standardOB
            OBProfile.CUSTOM -> customOB
        }

    /** Share withheld as preliminary tax, for the current income year. */
    @delegate:Transient
    val withholdingRate: Double by lazy { withholdingRate(currentIncomeYear()) }

    fun withholdingRate(incomeYear: Int): Double {
        if (!hasWage) return 0.0
        return when (taxMode) {
            TaxMode.FLAT -> taxRate.coerceIn(0.0, 1.0)
            TaxMode.TABLE -> {
                val monthly = java.math.BigDecimal.valueOf(grossHourlyRate) *
                    (java.math.BigDecimal.ONE + java.math.BigDecimal.valueOf(vacationBonusRate)) *
                    java.math.BigDecimal.valueOf(expectedMonthlyHours)
                SwedishIncomeTax.withholdingRate(monthly, incomeYear, java.math.BigDecimal.valueOf(municipalTaxRate)).toDouble()
            }
        }
    }

    fun grossRate(type: ShiftType): Double {
        if (!hasWage) return 0.0
        return grossHourlyRate + activeOB[type]
    }

    /** Net pay for one hour, including vacation pay and withheld tax. */
    fun rate(type: ShiftType): Double {
        if (!hasWage) return 0.0
        val taxable = grossRate(type) * (1.0 + vacationBonusRate)
        return taxable - taxable * withholdingRate
    }

    fun rateBreakdown(type: ShiftType): PayRateBreakdown {
        val gross = grossRate(type)
        val vacation = gross * vacationBonusRate
        val net = rate(type)
        return PayRateBreakdown(gross, vacation, (gross + vacation - net).coerceAtLeast(0.0), net)
    }

    companion object {
        const val DEFAULT_VACATION_BONUS_RATE = 0.125
        const val DEFAULT_TAX_RATE = 0.30
        /** Roughly the national average total municipal tax for 2026. */
        const val DEFAULT_MUNICIPAL_TAX_RATE = 0.3241
        const val STANDARD_HOURS_PER_MONTH = 160.0

        fun currentIncomeYear() = java.time.LocalDate.now(SwedishMarket.zone).year
    }
}

data class PayRateBreakdown(
    val grossPay: Double,
    val vacationPay: Double,
    val estimatedWithheldTax: Double,
    val netPay: Double,
)
