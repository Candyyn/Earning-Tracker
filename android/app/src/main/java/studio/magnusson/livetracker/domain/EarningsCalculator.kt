package studio.magnusson.livetracker.domain

import studio.magnusson.livetracker.data.OBWindows
import studio.magnusson.livetracker.data.PayPeriodEntity
import studio.magnusson.livetracker.data.ShiftEntity
import studio.magnusson.livetracker.data.ShiftType
import java.time.*
import java.time.temporal.TemporalAdjusters

/** A half-open time range, e.g. one month, used to count hours toward the month they were worked in. */
data class TimeInterval(val start: Instant, val end: Instant)

/**
 * Pay math follows Swedish local time regardless of the device's time zone,
 * like `SwedishMarket.calendar` on iOS. Tests may pass another [zone].
 */
class EarningsCalculator(val zone: ZoneId = SwedishMarket.zone) {
    fun earnings(shift: ShiftEntity, payPeriods: List<PayPeriodEntity>, workedUntil: Instant = shift.end, within: TimeInterval? = null): Double {
        return breakdown(shift, payPeriods, workedUntil, within).netPay
    }

    /**
     * Earnings for the part of [shift] worked before [workedUntil] that falls
     * inside [within]. A night shift crossing into a new month is split between them.
     */
    fun breakdown(
        shift: ShiftEntity,
        payPeriods: List<PayPeriodEntity>,
        workedUntil: Instant = shift.end,
        within: TimeInterval? = null,
    ): EarningsBreakdown {
        val end = minOf(workedUntil, shift.end)
        if (!shift.start.isBefore(end)) return EarningsBreakdown()
        val ranges = clip(workRanges(shift, end), within)
        return ranges.fold(EarningsBreakdown()) { totalBreakdown, (start, finish) ->
            var cursor = start
            var total = EarningsBreakdown()
            while (cursor < finish) {
                val period = payPeriods.firstOrNull { it.contains(cursor) }
                val next = minOf(finish, nextRateBoundary(cursor, payPeriods))
                val hours = Duration.between(cursor, next).toNanos() / 3_600_000_000_000.0
                period?.rateBreakdown(typeAt(cursor, period.obWindows))?.let { rate ->
                    total += EarningsBreakdown(
                        grossPay = rate.grossPay * hours,
                        vacationPay = rate.vacationPay * hours,
                        estimatedWithheldTax = rate.estimatedWithheldTax * hours,
                        netPay = rate.netPay * hours,
                    )
                }
                cursor = next
            }
            totalBreakdown + total
        }
    }

    fun durationsByType(shift: ShiftEntity, payPeriods: List<PayPeriodEntity>, workedUntil: Instant = shift.end, within: TimeInterval? = null): Map<ShiftType, Duration> {
        val end = minOf(workedUntil, shift.end)
        val durations = ShiftType.entries.associateWith { Duration.ZERO }.toMutableMap()
        if (!shift.start.isBefore(end)) return durations
        clip(workRanges(shift, end), within).forEach { (start, finish) ->
            var cursor = start
            while (cursor < finish) {
                val next = minOf(finish, nextRateBoundary(cursor, payPeriods))
                val type = typeAt(cursor, windowsAt(cursor, payPeriods))
                durations[type] = durations.getValue(type).plus(Duration.between(cursor, next))
                cursor = next
            }
        }
        return durations
    }

    /** Net pay per hour at [instant], or zero without a pay period. */
    fun hourlyRate(instant: Instant, payPeriods: List<PayPeriodEntity>): Double =
        payPeriods.firstOrNull { it.contains(instant) }?.let { it.rate(typeAt(instant, it.obWindows)) } ?: 0.0

    /** The OB hours in effect at [instant]. */
    fun windowsAt(instant: Instant, payPeriods: List<PayPeriodEntity>): OBWindows =
        payPeriods.firstOrNull { it.contains(instant) }?.obWindows ?: OBWindows.STANDARD

    /** The month containing [instant] in Swedish time. */
    fun monthInterval(month: YearMonth): TimeInterval =
        TimeInterval(month.atDay(1).atStartOfDay(zone).toInstant(), month.plusMonths(1).atDay(1).atStartOfDay(zone).toInstant())

    fun yearMonth(instant: Instant): YearMonth = YearMonth.from(instant.atZone(zone))

    private fun clip(ranges: List<Pair<Instant, Instant>>, within: TimeInterval?): List<Pair<Instant, Instant>> {
        if (within == null) return ranges
        return ranges.mapNotNull { (start, end) ->
            val s = maxOf(start, within.start)
            val e = minOf(end, within.end)
            if (s < e) s to e else null
        }
    }

    private fun workRanges(shift: ShiftEntity, end: Instant): List<Pair<Instant, Instant>> {
        val ranges = mutableListOf(shift.start to end)
        if (!shift.breakPaid && shift.breakStartEpochMillis != null && shift.breakEndEpochMillis != null &&
            shift.breakStartEpochMillis < shift.breakEndEpochMillis
        ) {
            val bs = Instant.ofEpochMilli(shift.breakStartEpochMillis).coerceIn(shift.start, end)
            val be = Instant.ofEpochMilli(shift.breakEndEpochMillis).coerceIn(shift.start, end)
            ranges.clear()
            if (shift.start < bs) ranges += shift.start to bs
            if (be < end) ranges += be to end
        }
        return ranges
    }

    /** The type shown for a shift; without [payPeriods] it uses the standard OB hours. */
    fun dominantType(shift: ShiftEntity, payPeriods: List<PayPeriodEntity> = emptyList()): ShiftType {
        if (!shift.start.isBefore(shift.end)) return ShiftType.DAY
        val durations = ShiftType.entries.associateWith { Duration.ZERO }.toMutableMap()
        var cursor = shift.start
        while (cursor < shift.end) {
            val next = minOf(shift.end, nextRateBoundary(cursor, payPeriods))
            val type = typeAt(cursor, windowsAt(cursor, payPeriods))
            durations[type] = durations.getValue(type).plus(Duration.between(cursor, next))
            cursor = next
        }
        if (durations.getValue(ShiftType.HOLIDAY_MAJOR) > Duration.ZERO) return ShiftType.HOLIDAY_MAJOR
        if (durations.getValue(ShiftType.HOLIDAY) > Duration.ZERO) return ShiftType.HOLIDAY
        if (durations.getValue(ShiftType.WEEKEND) > Duration.ZERO &&
            durations.getValue(ShiftType.DAY).isZero &&
            durations.getValue(ShiftType.EVENING).isZero &&
            durations.getValue(ShiftType.NIGHT).isZero
        ) return ShiftType.WEEKEND
        return listOf(ShiftType.DAY, ShiftType.EVENING, ShiftType.NIGHT, ShiftType.WEEKEND)
            .maxBy { durations.getValue(it) }
    }

    /** The next time the hourly rate may change: a new OB window, a public holiday or another pay period. */
    private fun nextRateBoundary(after: Instant, payPeriods: List<PayPeriodEntity>): Instant {
        val periodEdges = payPeriods.flatMap { listOf(it.effectiveStart, it.effectiveEnd) }.filter { it > after }
        return (periodEdges + nextScheduleBoundary(after, windowsAt(after, payPeriods))).min()
    }

    fun nextScheduleBoundary(after: Instant, windows: OBWindows): Instant {
        val local = after.atZone(zone)
        val dates = (local.year - 1..local.year + 1).flatMap { HolidayCalendar.boundaries(it, zone) }
        val clockBoundaries = windows.boundaryMinutes.map { minute ->
            val time = LocalTime.of(minute / 60, minute % 60)
            val today = instantOf(local.toLocalDate().atTime(time))
            if (today > after) today else instantOf(local.toLocalDate().plusDays(1).atTime(time))
        }
        return (clockBoundaries + dates).filter { it > after }.minOrNull()
            ?: after.plus(Duration.ofDays(1))
    }

    /** A time skipped when clocks go forward counts as the moment they change, like on iOS. */
    private fun instantOf(local: LocalDateTime): Instant {
        val transition = zone.rules.getTransition(local)
        return if (transition != null && transition.isGap) transition.instant else local.atZone(zone).toInstant()
    }

    fun typeAt(instant: Instant, windows: OBWindows): ShiftType {
        val time = instant.atZone(zone)
        if (HolidayCalendar.isMajor(time)) return ShiftType.HOLIDAY_MAJOR
        if (HolidayCalendar.isHoliday(time)) return ShiftType.HOLIDAY
        val daysAfterMonday = time.dayOfWeek.value - 1
        return windows.typeAt(daysAfterMonday * OBWindows.MINUTES_PER_DAY + time.hour * 60 + time.minute)
    }
}

data class EarningsBreakdown(
    val grossPay: Double = 0.0,
    val vacationPay: Double = 0.0,
    val estimatedWithheldTax: Double = 0.0,
    val netPay: Double = 0.0,
) {
    val taxableGross get() = grossPay + vacationPay
    operator fun plus(other: EarningsBreakdown) = EarningsBreakdown(
        grossPay + other.grossPay,
        vacationPay + other.vacationPay,
        estimatedWithheldTax + other.estimatedWithheldTax,
        netPay + other.netPay,
    )
}

object HolidayCalendar {
    fun boundaries(year: Int, zone: ZoneId = SwedishMarket.zone): List<Instant> {
        val easter = easterSunday(year)
        val midsummer = LocalDate.of(year, 6, 19).with(TemporalAdjusters.nextOrSame(DayOfWeek.FRIDAY))
        val ranges = mutableListOf<Pair<ZonedDateTime, ZonedDateTime>>()
        listOf(
            LocalDate.of(year, 1, 6), easter.plusDays(39), LocalDate.of(year, 5, 1),
            LocalDate.of(year, 10, 31).with(TemporalAdjusters.nextOrSame(DayOfWeek.SATURDAY)),
            LocalDate.of(year, 6, 6),
        ).forEach { day -> ranges += day.atTime(7, 0).atZone(zone) to nextWeekday(day).atStartOfDay(zone) }
        listOf(
            Triple(easter.minusDays(3), 18, easter.plusDays(1)),
            Triple(easter.plusDays(48), 7, easter.plusDays(49)),
            Triple(midsummer, 7, midsummer.plusDays(1)),
            Triple(LocalDate.of(year, 12, 24), 7, LocalDate.of(year, 12, 26)),
            Triple(LocalDate.of(year, 12, 31), 7, LocalDate.of(year + 1, 1, 1)),
        ).forEach { (start, hour, end) -> ranges += start.atTime(hour, 0).atZone(zone) to nextWeekday(end).atStartOfDay(zone) }
        return ranges.flatMap { listOf(it.first.toInstant(), it.second.toInstant()) }.distinct()
    }

    fun isHoliday(time: ZonedDateTime): Boolean {
        return (time.year - 1..time.year + 1).any { year ->
            val easter = easterSunday(year)
            val days = listOf(
                LocalDate.of(year, 1, 6), easter.plusDays(39), LocalDate.of(year, 5, 1),
                LocalDate.of(year, 10, 31).with(TemporalAdjusters.nextOrSame(DayOfWeek.SATURDAY)),
                LocalDate.of(year, 6, 6),
            )
            days.any { day -> time >= day.atTime(7, 0).atZone(time.zone) && time < nextWeekday(day).atStartOfDay(time.zone) }
        }
    }

    fun isMajor(time: ZonedDateTime): Boolean {
        return (time.year - 1..time.year + 1).any { year ->
            val easter = easterSunday(year)
            val midsummer = LocalDate.of(year, 6, 19).with(TemporalAdjusters.nextOrSame(DayOfWeek.FRIDAY))
            listOf(
                Triple(easter.minusDays(3), 18, easter.plusDays(1)),
                Triple(easter.plusDays(48), 7, easter.plusDays(49)),
                Triple(midsummer, 7, midsummer.plusDays(1)),
                Triple(LocalDate.of(year, 12, 24), 7, LocalDate.of(year, 12, 26)),
                Triple(LocalDate.of(year, 12, 31), 7, LocalDate.of(year + 1, 1, 1)),
            ).any { (start, hour, lastHoliday) ->
                time >= start.atTime(hour, 0).atZone(time.zone) && time < nextWeekday(lastHoliday).atStartOfDay(time.zone)
            }
        }
    }

    private fun nextWeekday(date: LocalDate): LocalDate {
        var candidate = date.plusDays(1)
        while (candidate.dayOfWeek in setOf(DayOfWeek.SATURDAY, DayOfWeek.SUNDAY)) candidate = candidate.plusDays(1)
        return candidate
    }

    fun easterSunday(year: Int): LocalDate {
        val a = year % 19; val b = year / 100; val c = year % 100; val d = b / 4; val e = b % 4
        val f = (b + 8) / 25; val g = (b - f + 1) / 3; val h = (19 * a + b - d - g + 15) % 30
        val i = c / 4; val k = c % 4; val l = (32 + 2 * e + 2 * i - h - k) % 7
        val m = (a + 11 * h + 22 * l) / 451
        val month = (h + l - 7 * m + 114) / 31
        val day = (h + l - 7 * m + 114) % 31 + 1
        return LocalDate.of(year, month, day)
    }
}

private fun Instant.coerceIn(min: Instant, max: Instant) = when { this < min -> min; this > max -> max; else -> this }
