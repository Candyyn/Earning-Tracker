package studio.magnusson.livetracker

import android.app.Application
import android.Manifest
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import studio.magnusson.livetracker.data.*
import studio.magnusson.livetracker.domain.EarningsBreakdown
import studio.magnusson.livetracker.domain.EarningsCalculator
import studio.magnusson.livetracker.domain.TaxRefundCalculator
import studio.magnusson.livetracker.domain.TaxRefundForecast
import studio.magnusson.livetracker.domain.TimeInterval
import java.time.*

data class MainUiState(
    val shifts: List<ShiftEntity> = emptyList(),
    val payPeriods: List<PayPeriodEntity> = emptyList(),
    val month: YearMonth = YearMonth.now(),
    val preferences: AppPreferences = AppPreferences(),
    val now: Instant = Instant.now(),
    val isLoading: Boolean = true,
    val error: String? = null,
    val calendarStatus: CalendarSyncStatus = CalendarSyncStatus.DISCONNECTED,
    val calendarTitle: String? = null,
)

enum class CalendarSyncStatus { DISCONNECTED, PERMISSION_REQUIRED, CONNECTED, SYNCING, FAILED }

/** A shift to open, from a calendar event's link. */
data class ShiftLinkRequest(val shiftId: String, val requestId: Long = System.nanoTime())

class MainViewModel(application: Application, private val savedStateHandle: SavedStateHandle) : AndroidViewModel(application) {
    private val app = application as LiveTrackerApplication
    val calculator = EarningsCalculator()
    private val taxCalculator = TaxRefundCalculator()
    private val shiftRepository = ShiftRepository(app.database.shiftDao(), calculator)
    private val payPeriodRepository = PayPeriodRepository(app.database)
    private val calendarRepository = CalendarSyncRepository(
        app.database,
        // Provider calls run on the IO dispatcher, where a blocking read is fine.
        CalendarProviderAdapter(app) { runBlocking { app.preferences.preferences.first().selectedCalendarId } },
        calculator,
    )
    private val calendarDeviceBinding = CalendarDeviceBindingRepository(app, app.database, app.preferences)
    private val month = MutableStateFlow(savedStateHandle.get<String>("selected_month")?.let(YearMonth::parse) ?: calculator.yearMonth(Instant.now()))
    private val error = MutableStateFlow<String?>(null)
    private val calendarStatus = MutableStateFlow(CalendarSyncStatus.DISCONNECTED)
    private val calendarTitle = MutableStateFlow<String?>(null)
    private val _calendarChoices = MutableStateFlow<List<CalendarChoice>>(emptyList())
    val calendarChoices: StateFlow<List<CalendarChoice>> = _calendarChoices
    /** Set when calendar access was granted but no calendar is obvious; the UI shows the picker. */
    private val _calendarChoiceNeeded = MutableStateFlow(false)
    val calendarChoiceNeeded: StateFlow<Boolean> = _calendarChoiceNeeded
    private val _shiftLink = MutableStateFlow<ShiftLinkRequest?>(null)
    val shiftLink: StateFlow<ShiftLinkRequest?> = _shiftLink

    private var cachedShiftSource: List<ShiftEntity>? = null
    private val cachedMonths = mutableMapOf<YearMonth, List<ShiftEntity>>()

    init {
        viewModelScope.launch {
            runCatching { calendarDeviceBinding.ensureCurrentDevice() }
                .onFailure { error.value = friendlyMessage(it) }
            refreshCalendarStateValue()
        }
        viewModelScope.launch {
            // People who set up pay before first-run setup existed skip it.
            val preferences = app.preferences.preferences.first()
            if (!preferences.hasCompletedOnboarding && payPeriodRepository.periods.first().any { it.grossHourlyRate > 0 }) {
                app.preferences.setHasCompletedOnboarding(true)
            }
        }
    }

    val state = combine(
        shiftRepository.shifts,
        payPeriodRepository.periods,
        month,
        app.preferences.preferences,
    ) { shifts, periods, selectedMonth, preferences ->
        MainUiState(
            shifts = shifts,
            payPeriods = periods,
            month = selectedMonth,
            preferences = preferences,
            now = Instant.now(),
            isLoading = false,
        )
    }.combine(error) { loaded, message -> loaded.copy(error = message) }
        .combine(calendarStatus) { loaded, status -> loaded.copy(calendarStatus = status) }
        .combine(calendarTitle) { loaded, title -> loaded.copy(calendarTitle = title) }
        .catch { cause -> emit(MainUiState(isLoading = false, error = friendlyMessage(cause))) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), MainUiState())

    // region Earnings

    private fun workedUntil(shift: ShiftEntity, now: Instant) = if (now in shift.start..shift.end) now else shift.end

    fun monthInterval(month: YearMonth): TimeInterval = calculator.monthInterval(month)

    /** Shifts with any time in the selected month; a night shift crossing months shows in both. */
    fun selectedMonthShifts(s: MainUiState) = shiftsForMonth(s.shifts, s.month)

    /** Only each month's own hours count toward its totals. */
    fun monthEarnings(s: MainUiState): Double {
        val interval = monthInterval(s.month)
        return selectedMonthShifts(s).sumOf { calculator.earnings(it, s.payPeriods, workedUntil(it, s.now), interval) }
    }

    fun dashboardEarnings(s: MainUiState): Double {
        val current = calculator.yearMonth(s.now)
        val interval = monthInterval(current)
        return shiftsForMonth(s.shifts, current)
            .filter { it.start <= s.now }
            .sumOf { calculator.earnings(it, s.payPeriods, workedUntil(it, s.now), interval) }
    }

    fun activeShift(s: MainUiState) = s.shifts.firstOrNull { s.now >= it.start && s.now < it.end }

    fun isOnBreak(s: MainUiState): Boolean {
        val shift = activeShift(s) ?: return false
        val start = shift.breakStartEpochMillis?.let(Instant::ofEpochMilli) ?: return false
        val end = shift.breakEndEpochMillis?.let(Instant::ofEpochMilli) ?: return false
        return s.now >= start && s.now < end
    }

    fun currentType(s: MainUiState) = calculator.typeAt(s.now, calculator.windowsAt(s.now, s.payPeriods))

    /** Worked out from the current settings, so it follows changes to the OB hours. */
    fun dominantType(shift: ShiftEntity, s: MainUiState) = calculator.dominantType(shift, s.payPeriods)

    /** Net pay per hour right now; zero between shifts and on breaks. */
    fun currentRate(s: MainUiState): Double {
        if (activeShift(s) == null || isOnBreak(s)) return 0.0
        return calculator.hourlyRate(s.now, s.payPeriods)
    }

    fun shiftEarnings(shift: ShiftEntity, s: MainUiState) = calculator.earnings(shift, s.payPeriods, workedUntil(shift, s.now))

    fun monthDurations(s: MainUiState): Map<ShiftType, Duration> {
        val interval = monthInterval(s.month)
        val result = ShiftType.entries.associateWith { Duration.ZERO }.toMutableMap()
        selectedMonthShifts(s).forEach { shift ->
            calculator.durationsByType(shift, s.payPeriods, workedUntil(shift, s.now), interval)
                .forEach { (type, duration) -> result[type] = result.getValue(type).plus(duration) }
        }
        return result
    }

    private fun shiftsForMonth(shifts: List<ShiftEntity>, month: YearMonth): List<ShiftEntity> {
        if (cachedShiftSource !== shifts) {
            cachedShiftSource = shifts
            cachedMonths.clear()
        }
        return cachedMonths.getOrPut(month) {
            val interval = monthInterval(month)
            shifts.filter { it.end > interval.start && it.start < interval.end }
        }
    }

    fun taxForecast(s: MainUiState, year: Int): TaxRefundForecast? {
        val monthly = (1..12).mapNotNull { monthNumber ->
            val interval = monthInterval(YearMonth.of(year, monthNumber))
            val breakdown = s.shifts.filter { it.end > interval.start && it.start < interval.end }
                .fold(EarningsBreakdown()) { total, shift -> total + calculator.breakdown(shift, s.payPeriods, shift.end, interval) }
            monthNumber.takeIf { breakdown.taxableGross > 0.0 }?.let { it to breakdown }
        }.toMap()
        return taxCalculator.forecast(year, monthly)
    }

    // endregion

    // region Navigation

    fun previousMonth() { month.update { it.minusMonths(1) }; savedStateHandle["selected_month"] = month.value.toString() }
    fun nextMonth() { month.update { it.plusMonths(1) }; savedStateHandle["selected_month"] = month.value.toString() }

    fun showMonth(value: YearMonth) { month.value = value; savedStateHandle["selected_month"] = value.toString() }

    /** Handles `livetracker://shift/<id>` from a calendar event. */
    fun openShiftLink(uri: android.net.Uri?) {
        if (uri?.scheme?.lowercase() != "livetracker" || uri.host?.lowercase() != "shift") return
        val id = uri.pathSegments.firstOrNull()?.takeIf { it.isNotBlank() } ?: return
        _shiftLink.value = ShiftLinkRequest(id)
    }

    fun consumeShiftLink() { _shiftLink.value = null }

    // endregion

    // region Pay settings

    fun updatePeriod(id: String, mutate: (PayPeriodEntity) -> PayPeriodEntity) = runOperation { payPeriodRepository.update(id, mutate) }
    fun updateAllPeriods(mutate: (PayPeriodEntity) -> PayPeriodEntity) = runOperation { payPeriodRepository.updateAll(mutate) }

    fun updateOBProfile(id: String, profile: OBProfile) = updatePeriod(id) { it.withOBProfile(profile) }

    fun splitPeriod(id: String, start: Instant) = runOperation { payPeriodRepository.splitPeriod(id, start) }
    fun deletePeriod(id: String) = runOperation { payPeriodRepository.deletePeriod(id) }
    fun updatePeriodRange(id: String, start: Instant, end: Instant) = runOperation { payPeriodRepository.updateRange(id, start, end) }

    // endregion

    // region Preferences

    fun setShowEarned(value: Boolean) = runOperation { app.preferences.setShowEarned(value) }
    fun setHideInRecents(value: Boolean) = runOperation { app.preferences.setHideInRecents(value) }
    fun completeOnboarding() = runOperation { app.preferences.setHasCompletedOnboarding(true) }

    // endregion

    // region Shifts

    fun save(shift: ShiftEntity) = save(shift) { }
    fun save(shift: ShiftEntity, completion: (Boolean) -> Unit) = viewModelScope.launch {
        val localSave = runCatching { shiftRepository.save(shift) }
        if (localSave.isFailure) {
            error.value = friendlyMessage(localSave.exceptionOrNull())
            completion(false)
            return@launch
        }
        if (calendarEnabled()) {
            runCatching {
                val synced = calendarRepository.save(shift)
                shiftRepository.save(synced)
            }.onFailure {
                calendarStatus.value = CalendarSyncStatus.FAILED
                error.value = app.getString(R.string.shift_saved_calendar_failed, friendlyMessage(it))
            }
        }
        completion(true)
    }

    fun delete(shift: ShiftEntity) = runOperation {
        if (calendarEnabled()) calendarRepository.delete(shift) else shiftRepository.delete(shift)
    }

    // endregion

    // region Calendar

    fun refreshCalendarState() {
        viewModelScope.launch { refreshCalendarStateValue() }
    }

    fun setCalendarPermissionResult(granted: Boolean) = runOperation {
        app.preferences.setCalendarSyncEnabled(granted)
        if (!granted) {
            calendarStatus.value = CalendarSyncStatus.PERMISSION_REQUIRED
            return@runOperation
        }
        calendarStatus.value = CalendarSyncStatus.CONNECTED
        val title = calendarRepository.currentCalendarTitle()
        calendarTitle.value = title
        if (title == null) {
            // No calendar is obvious; let the user pick one instead of
            // creating a device-only calendar behind their back.
            _calendarChoiceNeeded.value = true
        } else {
            synchronizeCalendarInternal()
        }
    }

    fun loadCalendarChoices() = runOperation {
        require(hasCalendarPermission()) { "Calendar permission is required" }
        _calendarChoices.value = calendarRepository.availableCalendars()
        calendarTitle.value = calendarRepository.currentCalendarTitle()
    }

    fun dismissCalendarChoice() { _calendarChoiceNeeded.value = false }

    /**
     * Uses the calendar with [id], or a new local calendar when [id] is null.
     * Switching away from a calendar in use uploads every shift to the new one.
     */
    fun selectCalendar(id: Long?, completion: () -> Unit = {}) = runOperation {
        require(hasCalendarPermission()) { "Calendar permission is required" }
        val hadCalendar = calendarRepository.currentCalendarTitle() != null
        val target = id ?: calendarRepository.createShiftsCalendar()
        val previous = app.preferences.preferences.first().selectedCalendarId
        val isSwitching = previous != target && (hadCalendar || previous != null)
        calendarRepository.switchCalendar(forgetLinks = isSwitching) { app.preferences.setSelectedCalendarId(target) }
        app.preferences.setCalendarSyncEnabled(true)
        _calendarChoiceNeeded.value = false
        calendarTitle.value = calendarRepository.currentCalendarTitle()
        _calendarChoices.value = calendarRepository.availableCalendars()
        synchronizeCalendarInternal()
        completion()
    }

    fun disconnectCalendar() = runOperation {
        app.preferences.setCalendarSyncEnabled(false)
        calendarStatus.value = CalendarSyncStatus.DISCONNECTED
    }

    fun synchronizeCalendar() = runOperation { synchronizeCalendarInternal() }

    fun clearError() { error.value = null }

    private fun runOperation(block: suspend () -> Unit) = viewModelScope.launch {
        runCatching { block() }.onFailure {
            error.value = friendlyMessage(it)
            if (calendarStatus.value == CalendarSyncStatus.SYNCING) calendarStatus.value = CalendarSyncStatus.FAILED
        }
    }

    private suspend fun synchronizeCalendarInternal() {
        require(hasCalendarPermission()) { "Calendar permission is required" }
        calendarStatus.value = CalendarSyncStatus.SYNCING
        calendarRepository.synchronize()
        calendarTitle.value = calendarRepository.currentCalendarTitle()
        // The user may have disconnected while it ran.
        val stillEnabled = app.preferences.preferences.first().calendarSyncEnabled
        calendarStatus.value = if (stillEnabled) CalendarSyncStatus.CONNECTED else CalendarSyncStatus.DISCONNECTED
    }

    private suspend fun calendarEnabled() = app.preferences.preferences.first().calendarSyncEnabled && hasCalendarPermission()

    private suspend fun refreshCalendarStateValue() {
        calendarStatus.value = when {
            !app.preferences.preferences.first().calendarSyncEnabled -> CalendarSyncStatus.DISCONNECTED
            !hasCalendarPermission() -> CalendarSyncStatus.PERMISSION_REQUIRED
            calendarStatus.value == CalendarSyncStatus.SYNCING -> CalendarSyncStatus.SYNCING
            else -> CalendarSyncStatus.CONNECTED
        }
        if (hasCalendarPermission()) {
            calendarTitle.value = runCatching { calendarRepository.currentCalendarTitle() }.getOrNull()
        }
    }

    private fun hasCalendarPermission() =
        ContextCompat.checkSelfPermission(app, Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED &&
            ContextCompat.checkSelfPermission(app, Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED

    private fun friendlyMessage(error: Throwable?): String = when (error?.message) {
        "Shift must end after it starts" -> app.getString(R.string.shift_end_validation)
        "Break must be inside shift and end after it starts" -> app.getString(R.string.break_validation)
        "Pay period not found" -> app.getString(R.string.pay_period_unavailable)
        "New pay period must start inside an existing period" -> app.getString(R.string.period_inside_validation)
        "The final pay period cannot be deleted" -> app.getString(R.string.final_period_validation)
        "Start date must be before end date" -> app.getString(R.string.period_start_validation)
        "Start date overlaps previous pay period" -> app.getString(R.string.period_previous_overlap)
        "End date overlaps next pay period" -> app.getString(R.string.period_next_overlap)
        "Calendar permission is required" -> app.getString(R.string.calendar_permission_required)
        "No writable calendar is available" -> app.getString(R.string.no_writable_calendar)
        "Unable to create Shifts calendar" -> app.getString(R.string.calendar_create_failed)
        "Calendar provider did not return an event ID" -> app.getString(R.string.calendar_event_id_failed)
        "Calendar provider query failed" -> app.getString(R.string.calendar_query_failed)
        "The chosen calendar is unavailable" -> app.getString(R.string.calendar_unavailable)
        else -> app.getString(R.string.operation_failed)
    }
}
