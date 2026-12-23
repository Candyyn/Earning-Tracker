package studio.magnusson.livetracker

import android.Manifest
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import studio.magnusson.livetracker.data.OBProfile
import studio.magnusson.livetracker.data.OBWindows
import studio.magnusson.livetracker.data.PayPeriodEntity
import studio.magnusson.livetracker.data.ShiftType
import studio.magnusson.livetracker.data.TaxMode
import studio.magnusson.livetracker.domain.SwedishIncomeTax
import studio.magnusson.livetracker.domain.SwedishMarket
import java.text.DecimalFormat
import java.time.LocalDate
import kotlin.math.abs

// region Building blocks

@Composable internal fun SettingsSection(
    title: String?,
    footer: String? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        title?.let { Text(it.uppercase(), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        Card(Modifier.fillMaxWidth()) {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp), content = content)
        }
        footer?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
    }
}

@Composable internal fun LabeledRow(
    label: String,
    icon: ImageVector? = null,
    detail: String? = null,
    trailing: @Composable () -> Unit,
) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
        icon?.let { Icon(it, null, tint = MaterialTheme.colorScheme.onSurfaceVariant); Spacer(Modifier.width(12.dp)) }
        Column(Modifier.weight(1f)) {
            Text(label)
            detail?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        Spacer(Modifier.width(8.dp))
        trailing()
    }
}

private val decimalFormat get() = DecimalFormat("0.##")

internal fun formatDecimal(value: Double): String = if (value == 0.0) "" else decimalFormat.format(value)

/** Accepts both "182,50" and "182.50". */
internal fun parseDecimal(text: String): Double? =
    text.replace(" ", "").replace(" ", "").replace(',', '.').takeIf { it.isNotEmpty() }?.toDoubleOrNull()

/**
 * A number field that applies its value while typing, so dependent amounts
 * update immediately, without fighting the user's cursor.
 */
@Composable internal fun DecimalField(
    value: Double,
    onValue: (Double) -> Unit,
    label: String,
    modifier: Modifier = Modifier,
    suffix: String? = null,
    tag: String? = null,
    allowEmptyAsZero: Boolean = false,
) {
    var text by remember { mutableStateOf(formatDecimal(value)) }
    LaunchedEffect(value) {
        val parsed = parseDecimal(text) ?: if (allowEmptyAsZero) 0.0 else null
        if (parsed == null || abs(parsed - value) > 1e-6) text = formatDecimal(value)
    }
    OutlinedTextField(
        value = text,
        onValueChange = { input ->
            text = input
            val parsed = parseDecimal(input) ?: if (allowEmptyAsZero && input.isBlank()) 0.0 else null
            parsed?.let(onValue)
        },
        label = { Text(label) },
        suffix = suffix?.let { { Text(it) } },
        singleLine = true,
        isError = text.isNotBlank() && parseDecimal(text) == null,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
        modifier = modifier.then(if (tag != null) Modifier.testTag(tag) else Modifier),
    )
}

@Composable internal fun <T> ChoiceRow(options: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit) {
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        options.forEachIndexed { index, (value, label) ->
            SegmentedButton(
                selected = value == selected,
                onClick = { onSelect(value) },
                shape = SegmentedButtonDefaults.itemShape(index, options.size),
            ) { Text(label, maxLines = 2, textAlign = TextAlign.Center) }
        }
    }
}

@Composable internal fun MissingTaxRulesNotice(year: Int) {
    val fallback = year.coerceIn(SwedishIncomeTax.supportedYears.first, SwedishIncomeTax.supportedYears.last)
    Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.Top) {
        Icon(Icons.Default.Warning, null, tint = Color(0xffef6c00))
        Spacer(Modifier.width(8.dp))
        Text(stringResource(R.string.missing_tax_rules, year, fallback), style = MaterialTheme.typography.bodySmall)
    }
}

internal fun percent(value: Double) = value * 100.0

/** A masked amount that still tells TalkBack it is hidden. */
@Composable internal fun Amount(
    text: String,
    visible: Boolean,
    modifier: Modifier = Modifier,
    fontWeight: FontWeight? = null,
    color: Color = Color.Unspecified,
    style: androidx.compose.ui.text.TextStyle = LocalTextStyle.current,
) {
    val hidden = stringResource(R.string.amount_hidden)
    Text(
        if (visible) text else "••••",
        modifier.then(if (visible) Modifier else Modifier.semantics { contentDescription = hidden }),
        fontWeight = fontWeight,
        color = color,
        style = style,
    )
}

// endregion

// region Pay period settings

@Composable internal fun WageFields(period: PayPeriodEntity, onWage: (Double) -> Unit, onVacation: (Double) -> Unit, wageTag: String? = null) {
    DecimalField(period.grossHourlyRate, onWage, stringResource(R.string.hourly_wage_kr), Modifier.fillMaxWidth(), suffix = "kr", tag = wageTag, allowEmptyAsZero = true)
    DecimalField(percent(period.vacationBonusRate), { onVacation(it / 100.0) }, stringResource(R.string.vacation_pay), Modifier.fillMaxWidth(), suffix = "%")
}

/** Tax settings for one pay period; also used by first-run setup. */
@Composable internal fun TaxSettingsSection(period: PayPeriodEntity, vm: MainViewModel, applyToAll: Boolean = false) {
    val update: ((PayPeriodEntity) -> PayPeriodEntity) -> Unit = { mutate -> if (applyToAll) vm.updateAllPeriods(mutate) else vm.updatePeriod(period.id, mutate) }
    val currentYear = LocalDate.now(SwedishMarket.zone).year
    SettingsSection(
        stringResource(R.string.tax),
        stringResource(if (period.taxMode == TaxMode.FLAT) R.string.tax_flat_footer else R.string.tax_table_footer),
    ) {
        Text(stringResource(R.string.preliminary_tax), style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 4.dp))
        ChoiceRow(
            listOf(TaxMode.TABLE to stringResource(R.string.tax_table), TaxMode.FLAT to stringResource(R.string.flat_rate)),
            period.taxMode,
        ) { mode -> update { it.copy(taxMode = mode) } }
        if (period.taxMode == TaxMode.FLAT) {
            DecimalField(percent(period.taxRate), { value -> update { it.copy(taxRate = value / 100.0) } }, stringResource(R.string.tax_percent), Modifier.fillMaxWidth(), suffix = "%")
        } else {
            DecimalField(percent(period.municipalTaxRate), { value -> update { it.copy(municipalTaxRate = value / 100.0) } }, stringResource(R.string.municipal_tax), Modifier.fillMaxWidth(), suffix = "%")
            DecimalField(period.expectedMonthlyHours, { value -> update { it.copy(expectedMonthlyHours = value) } }, stringResource(R.string.hours_per_month), Modifier.fillMaxWidth())
            if (period.grossHourlyRate > 0) {
                LabeledRow(stringResource(R.string.withheld_in_tax)) {
                    Text(percentFormat(period.withholdingRate), fontWeight = FontWeight.SemiBold)
                }
            }
            if (!SwedishIncomeTax.hasRules(currentYear)) MissingTaxRulesNotice(currentYear)
        }
        Spacer(Modifier.height(4.dp))
    }
}

private fun percentFormat(rate: Double) = java.text.NumberFormat.getPercentInstance().apply {
    minimumFractionDigits = 1
    maximumFractionDigits = 1
}.format(rate)

private val editableObTypes = listOf(ShiftType.EVENING, ShiftType.NIGHT, ShiftType.WEEKEND, ShiftType.HOLIDAY, ShiftType.HOLIDAY_MAJOR)

/** Unsocial-hours (OB) settings for one pay period; also used by first-run setup. */
@Composable internal fun OBSettingsSection(period: PayPeriodEntity, vm: MainViewModel, applyToAll: Boolean = false) {
    SettingsSection(stringResource(R.string.ob_section), stringResource(R.string.ob_footer)) {
        Text(stringResource(R.string.ob_rules), style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 4.dp))
        ChoiceRow(
            listOf(OBProfile.MONTHLY_SALARY_DIVISORS to stringResource(R.string.ob_formula), OBProfile.CUSTOM to stringResource(R.string.ob_custom)),
            period.obProfile,
        ) { profile ->
            if (applyToAll) vm.updateAllPeriods { it.withOBProfile(profile) } else vm.updateOBProfile(period.id, profile)
        }
        editableObTypes.forEach { type ->
            if (period.obProfile == OBProfile.CUSTOM) {
                DecimalField(
                    period.customOB[type],
                    { amount ->
                        val mutate: (PayPeriodEntity) -> PayPeriodEntity = { it.withCustomOB(it.customOB.with(type, amount.coerceAtLeast(0.0))) }
                        if (applyToAll) vm.updateAllPeriods(mutate) else vm.updatePeriod(period.id, mutate)
                    },
                    "${typeLabel(type)} · ${obWindow(type, period.obWindows)}",
                    Modifier.fillMaxWidth(),
                    suffix = "kr",
                    allowEmptyAsZero = true,
                )
            } else {
                LabeledRow(typeLabel(type), detail = obWindow(type, period.obWindows)) {
                    Text(money(period.activeOB[type]), color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        Spacer(Modifier.height(4.dp))
    }
}

private enum class OBTimeField(val tag: String) {
    DAY("ob.dayStart"), EVENING("ob.eveningStart"), NIGHT("ob.nightStart"),
    WEEKEND_START("ob.weekendStart"), WEEKEND_END("ob.weekendEnd");

    fun get(windows: OBWindows) = when (this) {
        DAY -> windows.dayStart
        EVENING -> windows.eveningStart
        NIGHT -> windows.nightStart
        WEEKEND_START -> windows.weekendStart
        WEEKEND_END -> windows.weekendEnd
    }

    fun set(windows: OBWindows, value: Int) = when (this) {
        DAY -> windows.copy(dayStart = value)
        EVENING -> windows.copy(eveningStart = value)
        NIGHT -> windows.copy(nightStart = value)
        WEEKEND_START -> windows.copy(weekendStart = value)
        WEEKEND_END -> windows.copy(weekendEnd = value)
    }

    /** Changes the time of day and keeps the weekday of the weekend's start and end. */
    fun setTime(windows: OBWindows, minute: Int) =
        set(windows, get(windows) / OBWindows.MINUTES_PER_DAY * OBWindows.MINUTES_PER_DAY + minute)

    /** Changes the weekday, in days after Monday, and keeps the time of day. */
    fun setDay(windows: OBWindows, day: Int) =
        set(windows, day * OBWindows.MINUTES_PER_DAY + get(windows) % OBWindows.MINUTES_PER_DAY)
}

/** When the OB rates apply for one pay period; also used by first-run setup. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun OBWindowsSection(period: PayPeriodEntity, vm: MainViewModel, applyToAll: Boolean = false) {
    val windows = period.obWindows
    var editing by rememberSaveable { mutableStateOf<OBTimeField?>(null) }
    fun update(mutate: (OBWindows) -> OBWindows) {
        val change: (PayPeriodEntity) -> PayPeriodEntity = { it.withOBWindows(mutate(it.obWindows)) }
        if (applyToAll) vm.updateAllPeriods(change) else vm.updatePeriod(period.id, change)
    }

    @Composable fun TimeRow(field: OBTimeField, label: String) = LabeledRow(label) {
        OutlinedButton({ editing = field }, Modifier.testTag(field.tag)) {
            Text(clockTime(field.get(windows) % OBWindows.MINUTES_PER_DAY))
        }
    }

    SettingsSection(stringResource(R.string.ob_hours), stringResource(R.string.ob_hours_footer)) {
        TimeRow(OBTimeField.DAY, stringResource(R.string.ob_day_starts))
        TimeRow(OBTimeField.EVENING, stringResource(R.string.ob_evening_starts))
        TimeRow(OBTimeField.NIGHT, stringResource(R.string.ob_night_starts))
        TimeRow(OBTimeField.WEEKEND_START, stringResource(R.string.ob_weekend_starts))
        ChoiceRow(
            listOf(4 to stringResource(R.string.friday), 5 to stringResource(R.string.saturday)),
            windows.weekendStart / OBWindows.MINUTES_PER_DAY,
        ) { day -> update { OBTimeField.WEEKEND_START.setDay(it, day) } }
        TimeRow(OBTimeField.WEEKEND_END, stringResource(R.string.ob_weekend_ends))
        ChoiceRow(
            listOf(6 to stringResource(R.string.sunday), 7 to stringResource(R.string.monday)),
            windows.weekendEnd / OBWindows.MINUTES_PER_DAY,
        ) { day -> update { OBTimeField.WEEKEND_END.setDay(it, day) } }
        if (windows != OBWindows.STANDARD) {
            TextButton({ update { OBWindows.STANDARD } }, Modifier.testTag("ob.reset")) { Text(stringResource(R.string.ob_reset_hours)) }
        }
        Spacer(Modifier.height(4.dp))
    }

    editing?.let { field ->
        key(field) {
            val initial = field.get(windows) % OBWindows.MINUTES_PER_DAY
            val timeState = rememberTimePickerState(initial / 60, initial % 60, is24Hour = true)
            AlertDialog(
                onDismissRequest = { editing = null },
                title = { Text(stringResource(R.string.select_time)) },
                text = { TimePicker(timeState) },
                confirmButton = { TextButton({
                    val minute = timeState.hour * 60 + timeState.minute
                    update { field.setTime(it, minute) }
                    editing = null
                }) { Text(stringResource(R.string.ok)) } },
                dismissButton = { TextButton({ editing = null }) { Text(stringResource(R.string.cancel)) } },
            )
        }
    }
}

private fun clockTime(minutes: Int) = String.format(java.util.Locale.ROOT, "%02d:%02d", minutes / 60, minutes % 60)

/** For example "18:00–24:00", or a note that the type is unused. */
@Composable private fun timeRange(windows: OBWindows, type: ShiftType): String {
    val window = windows.weekdayWindow(type) ?: return stringResource(R.string.window_unused)
    if (window.start == window.end) return stringResource(R.string.window_all_day)
    return "${clockTime(window.start)}–${clockTime(window.end)}"
}

@Composable private fun weekendWindow(windows: OBWindows): String {
    val standard = OBWindows.STANDARD
    if (windows.weekendStart == standard.weekendStart && windows.weekendEnd == standard.weekendEnd) {
        return stringResource(R.string.window_weekend)
    }
    val day = OBWindows.MINUTES_PER_DAY
    val startDay = stringResource(if (windows.weekendStart < 5 * day) R.string.friday else R.string.saturday)
    val endDay = stringResource(if (windows.weekendEnd < OBWindows.MINUTES_PER_WEEK) R.string.sunday else R.string.monday)
    return "$startDay ${clockTime(windows.weekendStart % day)} – $endDay ${clockTime(windows.weekendEnd % day)}"
}

@Composable internal fun obWindow(type: ShiftType, windows: OBWindows): String = when (type) {
    ShiftType.DAY, ShiftType.EVENING, ShiftType.NIGHT ->
        if (windows.weekdayWindow(type) == null) stringResource(R.string.window_unused)
        else stringResource(R.string.window_weekdays, timeRange(windows, type))
    ShiftType.WEEKEND -> weekendWindow(windows)
    ShiftType.HOLIDAY -> stringResource(R.string.window_holiday)
    ShiftType.HOLIDAY_MAJOR -> stringResource(R.string.window_holiday_major)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun PayPeriodDetailScreen(state: MainUiState, vm: MainViewModel, periodId: String, back: () -> Unit) {
    BackHandler(onBack = back)
    val period = state.payPeriods.firstOrNull { it.id == periodId }
    var editingDates by rememberSaveable { mutableStateOf(false) }
    Scaffold(topBar = {
        TopAppBar({ Text(stringResource(R.string.pay_period)) }, navigationIcon = {
            IconButton(back, Modifier.testTag("payPeriod.back")) { Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back)) }
        })
    }) { padding ->
        if (period == null) {
            Box(Modifier.padding(padding).fillMaxSize(), contentAlignment = Alignment.Center) { Text(stringResource(R.string.pay_period_unavailable)) }
            return@Scaffold
        }
        Column(
            Modifier.padding(padding).fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp).imePadding(),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            SettingsSection(stringResource(R.string.gross_pay_section), stringResource(R.string.gross_pay_footer)) {
                WageFields(
                    period,
                    onWage = { rate -> vm.updatePeriod(period.id) { it.copy(grossHourlyRate = rate) } },
                    onVacation = { rate -> vm.updatePeriod(period.id) { it.copy(vacationBonusRate = rate) } },
                    wageTag = "payPeriod.hourlyRate",
                )
                Spacer(Modifier.height(4.dp))
            }
            TaxSettingsSection(period, vm)
            OBSettingsSection(period, vm)
            OBWindowsSection(period, vm)
            SettingsSection(stringResource(R.string.effective_period), stringResource(R.string.period_adjust_footer)) {
                LabeledRow(periodRange(period), Icons.Default.DateRange) {
                    TextButton({ editingDates = true }) { Text(stringResource(R.string.edit)) }
                }
            }
            SettingsSection(stringResource(R.string.estimated_net), stringResource(R.string.estimated_net_footer)) {
                listOf(
                    Triple(ShiftType.DAY, timeRange(period.obWindows, ShiftType.DAY), Icons.Default.LightMode),
                    Triple(ShiftType.EVENING, timeRange(period.obWindows, ShiftType.EVENING), Icons.Default.WbTwilight),
                    Triple(ShiftType.NIGHT, timeRange(period.obWindows, ShiftType.NIGHT), Icons.Default.DarkMode),
                    Triple(ShiftType.WEEKEND, obWindow(ShiftType.WEEKEND, period.obWindows), Icons.Default.DateRange),
                    Triple(ShiftType.HOLIDAY, null, Icons.Default.Flag),
                    Triple(ShiftType.HOLIDAY_MAJOR, null, Icons.Default.Star),
                ).forEach { (type, detail, icon) ->
                    LabeledRow(typeLabel(type), icon, detail) { Amount(money(period.rate(type)), state.preferences.showEarned) }
                }
            }
        }
    }
    if (editingDates && period != null) {
        PeriodDatesDialog(period, { editingDates = false }) { start, end -> vm.updatePeriodRange(period.id, start, end); editingDates = false }
    }
}

// endregion

// region Calendar picker

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun CalendarPickerScreen(state: MainUiState, vm: MainViewModel, back: () -> Unit) {
    BackHandler(onBack = back)
    val choices by vm.calendarChoices.collectAsStateWithLifecycle()
    var pending by remember { mutableStateOf<Pair<Long?, String>?>(null) }
    var working by remember { mutableStateOf(false) }
    val defaultName = stringResource(R.string.default_calendar_name)
    // Titles are not unique, so only fall back to one when it is unambiguous.
    val selectedId = state.preferences.selectedCalendarId
        ?: choices.singleOrNull { it.title == state.calendarTitle }?.id
    LaunchedEffect(Unit) { vm.loadCalendarChoices() }
    LaunchedEffect(state.calendarStatus) { if (state.calendarStatus != CalendarSyncStatus.SYNCING) working = false }
    fun apply(id: Long?) {
        working = true
        vm.selectCalendar(id) { back() }
    }
    fun choose(id: Long?, title: String) {
        // Switching away from a calendar in use deserves a confirmation; a first choice does not.
        when {
            state.calendarTitle == null -> apply(id)
            id == null || id != selectedId -> pending = id to title
        }
    }
    Scaffold(topBar = {
        TopAppBar({ Text(stringResource(R.string.choose_calendar)) }, navigationIcon = {
            IconButton(back, Modifier.testTag("calendarPicker.back")) { Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back)) }
        })
    }) { padding ->
        LazyColumn(Modifier.padding(padding).fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item { Text(stringResource(R.string.existing_calendars).uppercase(), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            if (choices.isEmpty()) item { Text(stringResource(R.string.no_calendars), style = MaterialTheme.typography.bodyMedium) }
            items(choices, key = { it.id }) { calendar ->
                val isSelected = calendar.id == selectedId
                Card(Modifier.fillMaxWidth().selectable(isSelected, enabled = !working) { choose(calendar.id, calendar.title) }) {
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(calendar.title)
                            Text(calendar.accountTitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (isSelected) Icon(Icons.Default.Check, stringResource(R.string.selected), tint = MaterialTheme.colorScheme.primary)
                    }
                }
            }
            item { Text(stringResource(R.string.calendar_picker_footer), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            item {
                OutlinedButton({ choose(null, defaultName) }, Modifier.fillMaxWidth().padding(top = 8.dp), enabled = !working) {
                    Icon(Icons.Default.Add, null); Spacer(Modifier.width(8.dp)); Text(stringResource(R.string.create_calendar, defaultName))
                }
            }
            item { Text(stringResource(R.string.create_calendar_footer), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            if (working) item { Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { CircularProgressIndicator() } }
        }
    }
    pending?.let { (id, title) ->
        AlertDialog(
            onDismissRequest = { pending = null },
            title = { Text(stringResource(R.string.switch_calendar_title)) },
            text = { Text(stringResource(R.string.switch_calendar_message)) },
            confirmButton = { Button({ pending = null; apply(id) }) { Text(stringResource(R.string.use_calendar, title)) } },
            dismissButton = { TextButton({ pending = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

// endregion

// region First-run setup

private enum class OnboardingStep { WELCOME, WAGE, TAX, OB, CALENDAR }

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun OnboardingScreen(state: MainUiState, vm: MainViewModel, openCalendarPicker: () -> Unit) {
    var step by rememberSaveable { mutableStateOf(OnboardingStep.WELCOME) }
    val period = state.payPeriods.firstOrNull()
    val hasConfiguredPay = state.payPeriods.any { it.grossHourlyRate > 0 }
    val calendarPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
        vm.setCalendarPermissionResult(result[Manifest.permission.READ_CALENDAR] == true && result[Manifest.permission.WRITE_CALENDAR] == true)
    }
    fun move(by: Int) { OnboardingStep.entries.getOrNull(step.ordinal + by)?.let { step = it } }
    BackHandler(enabled = step != OnboardingStep.WELCOME) { move(-1) }
    val title = stringResource(when (step) {
        OnboardingStep.WELCOME -> R.string.welcome
        OnboardingStep.WAGE -> R.string.pay
        OnboardingStep.TAX -> R.string.tax
        OnboardingStep.OB -> R.string.ob_title
        OnboardingStep.CALENDAR -> R.string.calendar
    })
    Scaffold(
        topBar = {
            CenterAlignedTopAppBar({ Text(title) }, navigationIcon = {
                if (step != OnboardingStep.WELCOME) IconButton({ move(-1) }, Modifier.testTag("onboarding.back")) { Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back)) }
            })
        },
        bottomBar = {
            Surface(tonalElevation = 3.dp) {
                Column(Modifier.fillMaxWidth().navigationBarsPadding().imePadding().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        { if (step == OnboardingStep.CALENDAR) vm.completeOnboarding() else move(1) },
                        Modifier.fillMaxWidth().heightIn(min = 52.dp).testTag("onboarding.next"),
                        enabled = step != OnboardingStep.WAGE || hasConfiguredPay,
                    ) { Text(stringResource(if (step == OnboardingStep.CALENDAR) R.string.done else R.string.continue_label)) }
                    Text(stringResource(R.string.step_of, step.ordinal + 1, OnboardingStep.entries.size), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        },
    ) { padding ->
        Column(
            Modifier.padding(padding).fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            when (step) {
                OnboardingStep.WELCOME -> {
                    Icon(Icons.Default.Payments, null, Modifier.size(48.dp), tint = Color(0xff2e7d32))
                    Text(stringResource(R.string.onboarding_headline), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                    Feature(Icons.Default.Schedule, stringResource(R.string.onboarding_feature_live))
                    Feature(Icons.Default.AccountBalance, stringResource(R.string.onboarding_feature_tax))
                    Feature(Icons.Default.CalendarMonth, stringResource(R.string.onboarding_feature_calendar))
                    Text(stringResource(R.string.onboarding_time), color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                OnboardingStep.WAGE -> if (period != null) SettingsSection(null, stringResource(R.string.wage_footer)) {
                    WageFields(
                        period,
                        onWage = { rate -> vm.updateAllPeriods { it.copy(grossHourlyRate = rate) } },
                        onVacation = { rate -> vm.updateAllPeriods { it.copy(vacationBonusRate = rate) } },
                        wageTag = "onboarding.hourlyRate",
                    )
                    Spacer(Modifier.height(4.dp))
                }
                OnboardingStep.TAX -> if (period != null) TaxSettingsSection(period, vm, applyToAll = true)
                OnboardingStep.OB -> if (period != null) {
                    OBSettingsSection(period, vm, applyToAll = true)
                    OBWindowsSection(period, vm, applyToAll = true)
                }
                OnboardingStep.CALENDAR -> SettingsSection(null, stringResource(R.string.calendar_optional_footer)) {
                    when (state.calendarStatus) {
                        CalendarSyncStatus.CONNECTED, CalendarSyncStatus.FAILED -> LabeledRow(stringResource(R.string.calendar), Icons.Default.CalendarMonth) {
                            TextButton(openCalendarPicker) { Text(state.calendarTitle ?: stringResource(R.string.choose)) }
                        }
                        CalendarSyncStatus.PERMISSION_REQUIRED -> Text(stringResource(R.string.calendar_denied_later), Modifier.padding(vertical = 8.dp))
                        CalendarSyncStatus.SYNCING -> Box(Modifier.fillMaxWidth().padding(8.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                        CalendarSyncStatus.DISCONNECTED -> TextButton({ calendarPermission.launch(arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)) }) {
                            Icon(Icons.Default.EditCalendar, null); Spacer(Modifier.width(8.dp)); Text(stringResource(R.string.connect_calendar))
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun Feature(icon: ImageVector, text: String) {
    Row(verticalAlignment = Alignment.Top) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.primary)
        Spacer(Modifier.width(12.dp))
        Text(text)
    }
}

// endregion
