package studio.magnusson.livetracker.data

/**
 * When each unsocial-hours (OB) rate applies, in Swedish local time. Same
 * rules as `OBWindows` on iOS.
 *
 * Day, evening and night only store when they start, in minutes after
 * midnight: each lasts until the next one begins, so there can be no gaps or
 * overlaps. When two start at the same time the earlier one (in the order day,
 * evening, night, day) is unused.
 *
 * The weekend is in minutes after Monday 00:00. It starts on Friday or
 * Saturday, and ends on Sunday or on the Monday after, which is past
 * [MINUTES_PER_WEEK].
 */
data class OBWindows(
    val dayStart: Int = 8 * 60,
    val eveningStart: Int = 18 * 60,
    val nightStart: Int = 0,
    val weekendStart: Int = 5 * MINUTES_PER_DAY,
    val weekendEnd: Int = 7 * MINUTES_PER_DAY,
) {
    /** Start and end in minutes after midnight; equal values mean the whole day. */
    data class Window(val start: Int, val end: Int)

    /** Keeps every value within what the settings allow. */
    fun sanitized() = OBWindows(
        dayStart = dayStart.coerceIn(0, MINUTES_PER_DAY - 1),
        eveningStart = eveningStart.coerceIn(0, MINUTES_PER_DAY - 1),
        nightStart = nightStart.coerceIn(0, MINUTES_PER_DAY - 1),
        weekendStart = weekendStart.coerceIn(4 * MINUTES_PER_DAY, 6 * MINUTES_PER_DAY - 1),
        weekendEnd = weekendEnd.coerceIn(6 * MINUTES_PER_DAY, 8 * MINUTES_PER_DAY - 1),
    )

    /** The weekday types in use and when they start. */
    private val weekdayStarts: List<Pair<ShiftType, Int>>
        get() = if (dayStart == eveningStart && eveningStart == nightStart) {
            listOf(ShiftType.DAY to dayStart)
        } else {
            buildList {
                if (dayStart != eveningStart) add(ShiftType.DAY to dayStart)
                if (eveningStart != nightStart) add(ShiftType.EVENING to eveningStart)
                if (nightStart != dayStart) add(ShiftType.NIGHT to nightStart)
            }
        }

    /** The hours for day, evening or night, or null when unused. An end at midnight is 24:00. */
    fun weekdayWindow(type: ShiftType): Window? {
        val starts = weekdayStarts
        val start = starts.firstOrNull { it.first == type }?.second ?: return null
        val length = starts.filter { it.first != type }.minOfOrNull { minutesBetween(start, it.second) } ?: 0
        val end = (start + length) % MINUTES_PER_DAY
        return Window(start, if (end == 0 && length > 0) MINUTES_PER_DAY else end)
    }

    /** The type for a weekday or weekend, leaving public holidays aside. */
    fun typeAt(minuteOfWeek: Int): ShiftType {
        if (minuteOfWeek in weekendStart until weekendEnd || minuteOfWeek + MINUTES_PER_WEEK < weekendEnd) {
            return ShiftType.WEEKEND
        }
        val minute = minuteOfWeek % MINUTES_PER_DAY
        // The type that started most recently is the one that applies.
        return weekdayStarts.minBy { minutesBetween(it.second, minute) }.first
    }

    /** Minutes after midnight when the type may change. */
    val boundaryMinutes: Set<Int>
        get() = setOf(0, dayStart, eveningStart, nightStart, weekendStart % MINUTES_PER_DAY, weekendEnd % MINUTES_PER_DAY)

    companion object {
        const val MINUTES_PER_DAY = 24 * 60
        const val MINUTES_PER_WEEK = 7 * MINUTES_PER_DAY
        val STANDARD = OBWindows()

        private fun minutesBetween(start: Int, end: Int) = (end - start + MINUTES_PER_DAY) % MINUTES_PER_DAY
    }
}
