package studio.magnusson.livetracker.data

import androidx.room.withTransaction
import kotlinx.coroutines.flow.Flow
import java.time.Instant
import java.util.UUID

class PayPeriodRepository(private val database: LiveTrackerDatabase) {
    private val dao = database.payPeriodDao()
    val periods: Flow<List<PayPeriodEntity>> = dao.observeAll()

    /** Changes one period's pay, tax or OB settings; values are clamped like on iOS. */
    suspend fun update(id: String, mutate: (PayPeriodEntity) -> PayPeriodEntity) = database.withTransaction {
        val period = dao.getAll().firstOrNull { it.id == id } ?: error("Pay period not found")
        dao.upsert(sanitized(mutate(period)))
    }

    /** Applies the same change to every pay period, used by first-run setup. */
    suspend fun updateAll(mutate: (PayPeriodEntity) -> PayPeriodEntity) = database.withTransaction {
        dao.getAll().forEach { dao.upsert(sanitized(mutate(it))) }
    }

    private fun sanitized(period: PayPeriodEntity): PayPeriodEntity {
        fun Double.finite(fallback: Double = 0.0) = takeIf(Double::isFinite) ?: fallback
        return period.copy(
            grossHourlyRate = period.grossHourlyRate.finite().coerceAtLeast(0.0),
            vacationBonusRate = period.vacationBonusRate.finite().coerceIn(0.0, 1.0),
            taxRate = period.taxRate.finite().coerceIn(0.0, 1.0),
            municipalTaxRate = period.municipalTaxRate.finite().coerceIn(0.0, 0.5),
            expectedMonthlyHours = period.expectedMonthlyHours.finite().coerceIn(0.0, 400.0),
            customObEvening = period.customObEvening.finite().coerceAtLeast(0.0),
            customObNight = period.customObNight.finite().coerceAtLeast(0.0),
            customObWeekend = period.customObWeekend.finite().coerceAtLeast(0.0),
            customObHoliday = period.customObHoliday.finite().coerceAtLeast(0.0),
            customObHolidayMajor = period.customObHolidayMajor.finite().coerceAtLeast(0.0),
        ).withOBWindows(period.obWindows.sanitized())
    }

    suspend fun splitPeriod(id: String, start: Instant): String = database.withTransaction {
        val periods = dao.getAll()
        val source = periods.firstOrNull { it.id == id } ?: error("Pay period not found")
        require(start.isAfter(source.effectiveStart) && start.isBefore(source.effectiveEnd)) {
            "New pay period must start inside an existing period"
        }
        val newId = UUID.randomUUID().toString()
        dao.upsert(source.copy(effectiveEndEpochMillis = start.toEpochMilli()))
        // The new period starts as a copy of the one it splits.
        dao.upsert(source.copy(id = newId, effectiveStartEpochMillis = start.toEpochMilli()))
        newId
    }

    suspend fun deletePeriod(id: String) = database.withTransaction {
        val periods = dao.getAll()
        require(periods.size > 1) { "The final pay period cannot be deleted" }
        val index = periods.indexOfFirst { it.id == id }
        require(index >= 0) { "Pay period not found" }
        val deleted = periods[index]
        if (index > 0) {
            dao.upsert(periods[index - 1].copy(effectiveEndEpochMillis = deleted.effectiveEndEpochMillis))
        } else {
            dao.upsert(periods[index + 1].copy(effectiveStartEpochMillis = deleted.effectiveStartEpochMillis))
        }
        dao.delete(deleted)
    }

    suspend fun updateRange(id: String, start: Instant, end: Instant) = database.withTransaction {
        val periods = dao.getAll()
        val index = periods.indexOfFirst { it.id == id }
        require(index >= 0) { "Pay period not found" }
        require(start.isBefore(end)) { "Start date must be before end date" }
        periods.getOrNull(index - 1)?.let { previous ->
            require(start.isAfter(previous.effectiveStart)) { "Start date overlaps previous pay period" }
            dao.upsert(previous.copy(effectiveEndEpochMillis = start.toEpochMilli()))
        }
        periods.getOrNull(index + 1)?.let { next ->
            require(end.isBefore(next.effectiveEnd)) { "End date overlaps next pay period" }
            dao.upsert(next.copy(effectiveStartEpochMillis = end.toEpochMilli()))
        }
        dao.upsert(periods[index].copy(effectiveStartEpochMillis = start.toEpochMilli(), effectiveEndEpochMillis = end.toEpochMilli()))
    }
}
