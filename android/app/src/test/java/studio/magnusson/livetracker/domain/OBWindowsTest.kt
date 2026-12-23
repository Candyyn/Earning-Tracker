package studio.magnusson.livetracker.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import studio.magnusson.livetracker.data.OBWindows
import studio.magnusson.livetracker.data.ShiftType

class OBWindowsTest {
    @Test fun standardHoursCoverTheWeek() {
        val windows = OBWindows.STANDARD
        assertEquals(OBWindows.Window(480, 1080), windows.weekdayWindow(ShiftType.DAY))
        assertEquals(OBWindows.Window(1080, 1440), windows.weekdayWindow(ShiftType.EVENING))
        assertEquals(OBWindows.Window(0, 480), windows.weekdayWindow(ShiftType.NIGHT))
        assertEquals(ShiftType.NIGHT, windows.typeAt(0))
        assertEquals(ShiftType.DAY, windows.typeAt(480))
        assertEquals(ShiftType.EVENING, windows.typeAt(5 * 1440 - 1))
        assertEquals(ShiftType.WEEKEND, windows.typeAt(5 * 1440))
        assertEquals(ShiftType.WEEKEND, windows.typeAt(7 * 1440 - 1))
    }

    /** Any order of start times, including equal ones, must show the same hours that are paid. */
    @Test fun shownHoursMatchTheTypesUsedForPay() {
        val starts = listOf(0, 360, 1095, 1320)
        for (day in starts) for (evening in starts) for (night in starts) {
            val windows = OBWindows(day, evening, night)
            val minutes = (0 until 1440).groupingBy { windows.typeAt(it) }.eachCount()
            for (type in listOf(ShiftType.DAY, ShiftType.EVENING, ShiftType.NIGHT)) {
                val window = windows.weekdayWindow(type)
                if (window == null) {
                    assertNull("$windows $type", minutes[type])
                } else {
                    val length = window.end - window.start + if (window.end > window.start) 0 else 1440
                    assertEquals("$windows $type", length, minutes[type])
                    assertEquals("$windows $type", type, windows.typeAt(window.start))
                }
            }
        }
    }

    @Test fun outOfRangeHoursAreClamped() {
        assertEquals(OBWindows(0, 1439, 60, 5760, 11519), OBWindows(-1, 5000, 60, 0, 99_999).sanitized())
    }
}
