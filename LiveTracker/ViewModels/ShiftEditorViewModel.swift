import Foundation
import Observation

@Observable
@MainActor
final class ShiftEditorViewModel {
    var start: Date {
        didSet { alignBreakWithShift() }
    }
    var end: Date
    var breakStart: Date
    var breakEnd: Date
    var breakPaid = false
    var includeBreak = false
    var editingShiftID: UUID?
    var selectedMonth: Date
    var errorMessage: String?
    var isEditorPresented = false
    var isDiscardConfirmationPresented = false
    private(set) var isSaving = false

    private struct Snapshot: Equatable {
        let start: Date
        let end: Date
        let breakStart: Date
        let breakEnd: Date
        let breakPaid: Bool
        let includeBreak: Bool
    }

    private let earningsViewModel: EarningsViewModel
    private let calendar: Calendar
    private let now: () -> Date
    private var originalSnapshot: Snapshot?

    init(
        earningsViewModel: EarningsViewModel,
        calendar: Calendar = SwedishMarket.calendar,
        now: @escaping () -> Date = Date.init
    ) {
        let currentDate = now()
        self.earningsViewModel = earningsViewModel
        self.calendar = calendar
        self.now = now
        self.start = currentDate
        self.end = currentDate
        self.breakStart = currentDate
        self.breakEnd = currentDate
        self.selectedMonth = calendar.dateInterval(of: .month, for: currentDate)?.start ?? currentDate
    }

    var isEditing: Bool {
        editingShiftID != nil
    }

    var isValid: Bool {
        validationMessage == nil
    }

    var validationMessage: String? {
        guard start < end else { return String(localized: "Passet måste sluta efter att det börjar.") }
        guard end.timeIntervalSince(start) <= 24 * 60 * 60 else {
            return String(localized: "Ett pass kan inte vara längre än 24 timmar.")
        }
        if includeBreak && !(start <= breakStart && breakStart < breakEnd && breakEnd <= end) {
            return String(localized: "Rasten måste ligga inom passet och sluta efter att den börjar.")
        }
        return nil
    }

    var isDirty: Bool {
        guard let originalSnapshot else { return false }
        return snapshot != originalSnapshot
    }

    func synchronizeCalendarIfEnabled(referenceDate: Date? = nil) async {
        earningsViewModel.calendarSync.refreshAuthorizationState()
        guard earningsViewModel.calendarSync.shouldSynchronize else { return }
        do {
            try await earningsViewModel.synchronizeCalendarIfEnabled(
                referenceDate: referenceDate ?? selectedMonth
            )
        } catch {
            errorMessage = String(localized: "Kalendersynken misslyckades: \(error.localizedDescription)")
        }
    }

    /// Starts a shift today, or on the first of `month` when that is another
    /// month than the current one. Its times are those of the latest shift,
    /// since most people work the same hours again.
    func presentNewShift(in month: Date? = nil) {
        let currentDate = now()
        let day = month.flatMap {
            calendar.isDate($0, equalTo: currentDate, toGranularity: .month) ? nil : $0
        } ?? currentDate
        editingShiftID = nil
        errorMessage = nil

        if let latest = try? earningsViewModel.shiftRepository.latestShift() {
            useTimes(of: latest, on: day)
        } else {
            let time = calendar.dateComponents([.hour, .minute], from: currentDate)
            // The last quarter of an hour, rather than a time like 14:37.
            let minute = (time.minute ?? 0) / 15 * 15
            start = calendar.date(bySettingHour: time.hour ?? 8, minute: minute, second: 0, of: day) ?? day
            end = start.addingTimeInterval(8 * 60 * 60)
            includeBreak = false
        }
        if !includeBreak {
            breakStart = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
            breakEnd = min(breakStart.addingTimeInterval(60 * 60), end)
            breakPaid = false
        }
        originalSnapshot = snapshot
        isEditorPresented = true
    }

    private func useTimes(of shift: Shift, on day: Date) {
        start = place(timeOf: shift.start, onOrAfter: calendar.startOfDay(for: day))
        end = place(timeOf: shift.end, onOrAfter: start)
        if end <= start {
            end = calendar.date(byAdding: .day, value: 1, to: end) ?? end
        }
        if let shiftBreakStart = shift.breakStart, let shiftBreakEnd = shift.breakEnd {
            includeBreak = true
            breakPaid = shift.breakPaid
            breakStart = place(timeOf: shiftBreakStart, onOrAfter: start)
            breakEnd = place(timeOf: shiftBreakEnd, onOrAfter: breakStart)
        } else {
            includeBreak = false
        }
    }

    func save() async {
        guard isValid else {
            errorMessage = validationMessage
            return
        }
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }

        // Let a running sync finish instead of failing; nothing below suspends,
        // so no new sync can start before this edit is written.
        await earningsViewModel.calendarSync.waitUntilIdle()

        let repository = earningsViewModel.shiftRepository
        let shift: Shift
        let isNewShift: Bool

        if let editingShiftID {
            do {
                guard let existing = try repository.shift(withID: editingShiftID) else {
                    errorMessage = String(localized: "Passet har tagits bort, troligen i iCloud-kalendern. Stäng och öppna passlistan igen.")
                    return
                }
                shift = existing
            } catch {
                errorMessage = String(localized: "Passet kunde inte läsas: \(error.localizedDescription)")
                return
            }
            isNewShift = false
        } else {
            shift = Shift(start: start, end: end)
            isNewShift = true
        }

        var link: CalendarEventLink?
        if earningsViewModel.calendarSync.shouldSynchronize {
            // iCloud is authoritative: write it first, and leave the local
            // shift untouched if that fails.
            let candidate = Shift(
                id: shift.id,
                start: start,
                end: end,
                calendarEventId: shift.calendarEventId,
                calendarSyncIdentifier: shift.calendarSyncIdentifier,
                calendarRevision: shift.calendarRevision
            )
            applyEditorValues(to: candidate)
            do {
                link = try earningsViewModel.calendarSync.performMutation {
                    try repository.calendarService.save(candidate)
                }
            } catch {
                errorMessage = String(localized: "Passet ändrades inte eftersom iCloud-kalendern inte kunde uppdateras: \(error.localizedDescription)")
                return
            }
        }

        applyEditorValues(to: shift)
        if let link {
            shift.calendarEventId = link.eventIdentifiers
            shift.calendarSyncIdentifier = link.syncIdentifier
            shift.calendarRevision = link.revision
            shift.calendarMissingSince = nil
        }
        shift.updateDominantType(holidayService: repository.holidayService)
        do {
            if isNewShift {
                try repository.insert(shift)
            } else {
                try repository.save()
            }
            earningsViewModel.trackerService.invalidateCache()
        } catch {
            if link != nil {
                errorMessage = String(localized: "Passet sparades i iCloud men den lokala kopian kunde inte uppdateras: \(error.localizedDescription)")
                Task {
                    try? await earningsViewModel.synchronizeCalendarIfEnabled(referenceDate: selectedMonth)
                }
            } else {
                errorMessage = String(localized: "Passet kunde inte sparas: \(error.localizedDescription)")
            }
            return
        }
        closeEditor()
    }

    func edit(_ shift: Shift) {
        selectedMonth = calendar.dateInterval(of: .month, for: shift.start)?.start ?? shift.start
        start = shift.start
        end = shift.end
        if let shiftBreakStart = shift.breakStart, let shiftBreakEnd = shift.breakEnd {
            includeBreak = true
            breakStart = shiftBreakStart
            breakEnd = shiftBreakEnd
            breakPaid = shift.breakPaid
        } else {
            includeBreak = false
            let midpoint = shift.start.addingTimeInterval(shift.end.timeIntervalSince(shift.start) / 2)
            breakStart = midpoint
            breakEnd = min(midpoint.addingTimeInterval(60 * 60), shift.end)
            breakPaid = false
        }
        editingShiftID = shift.id
        errorMessage = nil
        originalSnapshot = snapshot
        isEditorPresented = true
    }

    func delete(_ shifts: [Shift]) async {
        await earningsViewModel.calendarSync.waitUntilIdle()
        let repository = earningsViewModel.shiftRepository
        // The sync may have removed some of these while we waited.
        let shifts = shifts.compactMap { try? repository.shift(withID: $0.id) }
        guard !shifts.isEmpty else { return }

        if earningsViewModel.calendarSync.shouldSynchronize {
            do {
                try earningsViewModel.calendarSync.performMutation {
                    for shift in shifts {
                        try repository.calendarService.delete(shift)
                    }
                }
            } catch {
                errorMessage = String(localized: "Passet togs inte bort eftersom iCloud-kalendern inte kunde uppdateras: \(error.localizedDescription)")
                return
            }
        }

        do {
            try repository.delete(shifts)
            earningsViewModel.trackerService.invalidateCache()
        } catch {
            errorMessage = String(localized: "Passen kunde inte tas bort: \(error.localizedDescription)")
            return
        }
    }

    func requestDismissal() {
        if isDirty {
            isDiscardConfirmationPresented = true
        } else {
            closeEditor()
        }
    }

    func discardChanges() {
        closeEditor()
    }

    func changeMonth(by value: Int) {
        guard let newDate = calendar.date(byAdding: .month, value: value, to: selectedMonth) else { return }
        selectedMonth = newDate
    }

    func applyPreset(startHour: Int, endHour: Int, breakStartHour: Int?, breakEndHour: Int?) {
        guard let presetStart = calendar.date(
            bySettingHour: startHour,
            minute: 0,
            second: 0,
            of: start
        ) else { return }

        let endDay = endHour < startHour
            ? calendar.date(byAdding: .day, value: 1, to: presetStart) ?? presetStart
            : presetStart

        guard let presetEnd = calendar.date(
            bySettingHour: endHour,
            minute: 0,
            second: 0,
            of: endDay
        ) else { return }

        start = presetStart
        end = presetEnd

        guard let breakStartHour, let breakEndHour else {
            includeBreak = false
            return
        }

        includeBreak = true
        breakPaid = false
        breakStart = calendar.date(
            bySettingHour: breakStartHour,
            minute: 0,
            second: 0,
            of: presetStart
        ) ?? presetStart
        breakEnd = calendar.date(
            bySettingHour: breakEndHour,
            minute: 0,
            second: 0,
            of: presetStart
        ) ?? breakStart
    }

    /// The break pickers only edit the time of day. Places that time inside
    /// the shift, so a 02:00 break on a 22:00-07:00 shift lands on the
    /// following day.
    func setBreakStart(timeOf date: Date) {
        let duration = breakEnd.timeIntervalSince(breakStart)
        breakStart = place(timeOf: date, onOrAfter: start)
        if breakEnd <= breakStart {
            breakEnd = breakStart.addingTimeInterval(max(duration, 0))
        }
    }

    func setBreakEnd(timeOf date: Date) {
        breakEnd = place(timeOf: date, onOrAfter: breakStart)
    }

    /// Keeps the break's time of day but moves it onto the shift's dates
    /// whenever the shift start changes.
    private func alignBreakWithShift() {
        let duration = max(0, breakEnd.timeIntervalSince(breakStart))
        let alignedStart = place(timeOf: breakStart, onOrAfter: start)
        guard alignedStart != breakStart else { return }
        breakStart = alignedStart
        breakEnd = alignedStart.addingTimeInterval(duration)
    }

    /// The first moment at or after `anchor` whose hour and minute match `date`.
    private func place(timeOf date: Date, onOrAfter anchor: Date) -> Date {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        guard let sameDay = calendar.date(
            bySettingHour: time.hour ?? 0,
            minute: time.minute ?? 0,
            second: 0,
            of: anchor
        ) else { return date }
        if sameDay >= anchor { return sameDay }
        return calendar.date(byAdding: .day, value: 1, to: sameDay) ?? sameDay
    }

    private var snapshot: Snapshot {
        Snapshot(
            start: start,
            end: end,
            breakStart: breakStart,
            breakEnd: breakEnd,
            breakPaid: breakPaid,
            includeBreak: includeBreak
        )
    }

    private func applyEditorValues(to shift: Shift) {
        shift.start = start
        shift.end = end
        shift.breakStart = includeBreak ? breakStart : nil
        shift.breakEnd = includeBreak ? breakEnd : nil
        shift.breakPaid = includeBreak && breakPaid
    }

    private func closeEditor() {
        isEditorPresented = false
        isDiscardConfirmationPresented = false
        editingShiftID = nil
        originalSnapshot = nil
    }
}
