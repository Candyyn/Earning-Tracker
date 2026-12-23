package studio.magnusson.livetracker.data

import androidx.room.withTransaction
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import studio.magnusson.livetracker.domain.EarningsCalculator
import java.time.Instant
import java.time.YearMonth

class CalendarSyncRepository(
    private val database: LiveTrackerDatabase,
    private val adapter: CalendarGateway,
    private val calculator: EarningsCalculator,
) {
    private val dao = database.shiftDao()

    /**
     * Held by everything that changes the calendar or its links. Overlapping
     * syncs could otherwise export a shift twice or bring a deleted one back.
     */
    private val mutex = Mutex()

    private suspend fun <T> exclusively(block: suspend CoroutineScope.() -> T): T =
        mutex.withLock { withContext(Dispatchers.IO, block) }

    suspend fun save(shift: ShiftEntity): ShiftEntity = exclusively {
        val link = adapter.save(shift)
        shift.copy(calendarEventId = link.eventIds, calendarSyncIdentifier = link.syncIdentifier)
    }

    /** Deletes the shift from the calendar and the app, so no sync can run in between. */
    suspend fun delete(shift: ShiftEntity) = exclusively {
        adapter.delete(shift)
        dao.delete(shift)
    }

    suspend fun availableCalendars(): List<CalendarChoice> = withContext(Dispatchers.IO) { adapter.availableCalendars() }

    suspend fun createShiftsCalendar(): Long = withContext(Dispatchers.IO) { adapter.createShiftsCalendar() }

    suspend fun currentCalendarTitle(): String? = withContext(Dispatchers.IO) { adapter.currentCalendarTitle() }

    /**
     * Switches calendars by running [select]. With [forgetLinks] the next sync
     * uploads every shift to the new calendar and imports what is already
     * there; the old calendar is left untouched. No sync may see the new
     * calendar with the old links: it would take every shift for deleted.
     */
    suspend fun switchCalendar(forgetLinks: Boolean, select: suspend () -> Unit) = exclusively {
        if (forgetLinks) dao.clearCalendarLinks()
        select()
    }

    suspend fun synchronize(reference: Instant = Instant.now()) = exclusively {
        val zone = calculator.zone
        val month = YearMonth.from(reference.atZone(zone))
        val start = month.minusMonths(1).atDay(1).atStartOfDay(zone).toInstant()
        val end = month.plusMonths(2).atDay(1).atStartOfDay(zone).toInstant()
        val fetched = adapter.fetch(start, end)
        database.withTransaction {
            val existing = dao.getBetween(start.toEpochMilli(), end.toEpochMilli())
            val byId = existing.associateBy { it.id }
            val bySync = existing.mapNotNull { shift -> shift.calendarSyncIdentifier?.let { it to shift } }.toMap()
            val byEvent = existing.flatMap { shift -> shift.calendarEventId?.split(';')?.map { it to shift }.orEmpty() }.toMap()
            val matched = mutableSetOf<String>()
            fetched.forEach { record ->
                val match = byId[record.id] ?: bySync[record.syncIdentifier]
                    ?: record.eventIds.split(';').firstNotNullOfOrNull(byEvent::get)
                val updated = ShiftEntity(
                    id = match?.id ?: record.id,
                    startEpochMillis = record.startEpochMillis,
                    endEpochMillis = record.endEpochMillis,
                    breakStartEpochMillis = record.breakStartEpochMillis,
                    breakEndEpochMillis = record.breakEndEpochMillis,
                    breakPaid = record.breakPaid,
                    calendarEventId = record.eventIds,
                    calendarSyncIdentifier = record.syncIdentifier,
                ).let { it.copy(dominantShiftType = calculator.dominantType(it)) }
                dao.upsert(updated)
                matched += updated.id
            }
            existing.filter { (it.calendarEventId != null || it.calendarSyncIdentifier != null) && it.id !in matched }
                .forEach { dao.delete(it) }
        }
        dao.getBetween(start.toEpochMilli(), end.toEpochMilli())
            .filter { it.calendarEventId == null && it.calendarSyncIdentifier == null }
            .forEach { shift ->
                val link = adapter.save(shift)
                dao.upsert(shift.copy(calendarEventId = link.eventIds, calendarSyncIdentifier = link.syncIdentifier))
            }
    }
}
