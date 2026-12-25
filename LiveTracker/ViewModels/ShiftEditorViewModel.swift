import Foundation
import Observation

@Observable
@MainActor
final class ShiftEditorViewModel {
    var start: Date {
        didSet {
            alignBreakWithShift()
            if days.count == 1 { days = [calendar.startOfDay(for: start)] }
        }
    }
    var end: Date
    var breakStart: Date
    var breakEnd: Date
    var breakPaid = false
    var includeBreak = false
    /// The days that get the shift, as starts of day. With several of them
    /// `start`, `end` and the break describe the shift on the first one.
    private(set) var days: Set<Date>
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
        let days: Set<Date>

        func apply(to shift: Shift) {
            shift.start = start
            shift.end = end
            shift.breakStart = includeBreak ? breakStart : nil
            shift.breakEnd = includeBreak ? breakEnd : nil
            shift.breakPaid = includeBreak && breakPaid
        }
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
        self.days = [calendar.startOfDay(for: currentDate)]
        self.selectedMonth = calendar.dateInterval(of: .month, for: currentDate)?.start ?? currentDate
    }

    var isEditing: Bool {
        editingShiftID != nil
    }

    var isValid: Bool {
        validationMessage == nil
    }

    var validationMessage: String? {
        guard !days.isEmpty else { return String(localized: "Välj minst en dag.") }
        guard start < end else { return String(localized: "Passet måste sluta efter att det börjar.") }
        guard end.timeIntervalSince(start) <= 24 * 60 * 60 else {
            return String(localized: "Ett pass kan inte vara längre än 24 timmar.")
        }
        if includeBreak && !(start <= breakStart && breakStart < breakEnd && breakEnd <= end) {
            return String(localized: "Rasten måste ligga inom passet och sluta efter att den börjar.")
        }
        if hasSeveralDays && skippedDays.count == days.count {
            return String(localized: "Alla valda dagar har redan ett pass på de här tiderna.")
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
        days = [calendar.startOfDay(for: day)]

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

        await change { [self] inCalendar in
            if !isEditing && hasSeveralDays {
                try await saveOnEveryDay(inCalendar: inCalendar)
            } else {
                try await saveShift(inCalendar: inCalendar)
            }
        }
    }

    /// Lets a running sync finish, then runs `operation` with nothing else
    /// allowed to touch the shifts until both the calendar and the local copy
    /// are written. `operation` shows its own errors; it throws those from the
    /// calendar only so the sync state can show that it failed.
    private func change(_ operation: @escaping @MainActor (_ inCalendar: Bool) async throws -> Void) async {
        let calendarSync = earningsViewModel.calendarSync
        await calendarSync.waitUntilIdle()
        if calendarSync.shouldSynchronize {
            try? await calendarSync.performMutation { try await operation(true) }
        } else {
            try? await operation(false)
        }
    }

    private func saveShift(inCalendar: Bool) async throws {
        let repository = earningsViewModel.shiftRepository
        // Taken now, so nothing can change them while the calendar is written.
        let values = snapshot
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
            shift = Shift(start: values.start, end: values.end)
            isNewShift = true
        }

        var link: CalendarEventLink?
        if inCalendar {
            // iCloud is authoritative: write it first, and leave the local
            // shift untouched if that fails.
            let draft = ShiftEventDraft(
                id: shift.id,
                start: values.start,
                end: values.end,
                breakStart: values.includeBreak ? values.breakStart : nil,
                breakEnd: values.includeBreak ? values.breakEnd : nil,
                breakPaid: values.includeBreak && values.breakPaid,
                calendarEventId: shift.calendarEventId,
                calendarRevision: shift.calendarRevision
            )
            do {
                link = try await repository.calendarService.save(draft)
            } catch {
                errorMessage = String(localized: "Passet ändrades inte eftersom iCloud-kalendern inte kunde uppdateras: \(error.localizedDescription)")
                throw error
            }
        }

        values.apply(to: shift)
        if let link {
            shift.setCalendarLink(link)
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
            reportLocalFailure(error, savedInCalendar: link != nil)
            return
        }
        closeEditor()
    }

    private func reportLocalFailure(_ error: Error, savedInCalendar: Bool) {
        guard savedInCalendar else {
            errorMessage = String(localized: "Passet kunde inte sparas: \(error.localizedDescription)")
            return
        }
        errorMessage = String(localized: "Passet sparades i iCloud men den lokala kopian kunde inte uppdateras: \(error.localizedDescription)")
        Task {
            try? await earningsViewModel.synchronizeCalendarIfEnabled(referenceDate: selectedMonth)
        }
    }

    // MARK: - Several days

    var hasSeveralDays: Bool {
        days.count != 1
    }

    /// Whether the shift ends on another day than it starts.
    var endsNextDay: Bool {
        end > start && !calendar.isDate(start, inSameDayAs: end)
    }

    /// Chosen days where another shift overlaps these times. They are left
    /// out, so a day is never counted twice.
    var skippedDays: [Date] {
        guard hasSeveralDays, start < end, let first = days.min(), let last = days.max(),
              let existing = try? earningsViewModel.shiftRepository.shifts(
                  from: moved(start, to: first), to: moved(end, to: last)
              ) else { return [] }
        return days.sorted().filter { day in
            let dayStart = moved(start, to: day)
            let dayEnd = moved(end, to: day)
            return existing.contains { $0.end > dayStart && $0.start < dayEnd }
        }
    }

    var newShiftCount: Int {
        days.count - skippedDays.count
    }

    /// Chooses the days and moves the shift to the first of them.
    func selectDays(_ newDays: Set<Date>) {
        days = Set(newDays.map { calendar.startOfDay(for: $0) })
        guard let first = days.min() else { return }
        let values = (
            start: moved(start, to: first), end: moved(end, to: first),
            breakStart: moved(breakStart, to: first), breakEnd: moved(breakEnd, to: first)
        )
        start = values.start
        end = values.end
        breakStart = values.breakStart
        breakEnd = values.breakEnd
    }

    /// Adds the days of the last chosen week to the week after it, so a
    /// recurring schedule takes one tap per week.
    func repeatLastWeek() {
        guard let last = days.max(),
              let week = calendar.dateInterval(of: .weekOfYear, for: last) else { return }
        let copies = days.filter { $0 >= week.start }.compactMap {
            calendar.date(byAdding: .day, value: 7, to: $0)
        }
        selectDays(days.union(copies))
    }

    /// With several days only the time of day is edited; a shift ending
    /// earlier than it starts ends the day after.
    func setStart(timeOf date: Date) {
        start = place(timeOf: date, onOrAfter: calendar.startOfDay(for: start))
        end = place(timeOf: end, onOrAfter: start)
    }

    func setEnd(timeOf date: Date) {
        end = place(timeOf: date, onOrAfter: start)
    }

    /// `date` moved as many days as `day` is from the first day of the shift,
    /// keeping its time of day also when the clocks change.
    private func moved(_ date: Date, to day: Date) -> Date {
        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: day).day ?? 0
        return calendar.date(byAdding: .day, value: offset, to: date) ?? date
    }

    private func saveOnEveryDay(inCalendar: Bool) async throws {
        let repository = earningsViewModel.shiftRepository
        let newDays = days.subtracting(skippedDays).sorted()
        var pending = newDays.map { day in
            let shift = Shift(start: moved(start, to: day), end: moved(end, to: day))
            if includeBreak {
                shift.breakStart = moved(breakStart, to: day)
                shift.breakEnd = moved(breakEnd, to: day)
                shift.breakPaid = breakPaid
            }
            shift.updateDominantType(holidayService: repository.holidayService)
            return shift
        }
        var saved: [Shift] = []
        var calendarError: Error?

        if inCalendar {
            // As for a single shift, iCloud goes first. If it fails halfway,
            // the shifts it did take are kept and the other days stay chosen.
            do {
                while let shift = pending.first {
                    shift.setCalendarLink(try await repository.calendarService.save(ShiftEventDraft(shift)))
                    saved.append(pending.removeFirst())
                }
            } catch {
                calendarError = error
            }
        } else {
            saved = pending
            pending = []
        }

        do {
            if !saved.isEmpty {
                try repository.insert(saved)
                earningsViewModel.trackerService.invalidateCache()
            }
        } catch {
            reportLocalFailure(error, savedInCalendar: inCalendar)
            return
        }

        if let calendarError {
            errorMessage = String(localized: "\(saved.count) av \(newDays.count) pass lades till. Resten kunde inte sparas i iCloud-kalendern: \(calendarError.localizedDescription)")
            selectDays(Set(newDays.suffix(pending.count)))
            throw calendarError
        }
        closeEditor()
    }

    func edit(_ shift: Shift) {
        days = [calendar.startOfDay(for: shift.start)]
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
        let ids = shifts.map(\.id)
        await change { [self] inCalendar in
            try await deleteShifts(withIDs: ids, inCalendar: inCalendar)
        }
    }

    private func deleteShifts(withIDs ids: [UUID], inCalendar: Bool) async throws {
        let repository = earningsViewModel.shiftRepository
        // A sync may have removed some of these while we waited.
        let shifts = ids.compactMap { try? repository.shift(withID: $0) }
        guard !shifts.isEmpty else { return }

        if inCalendar {
            do {
                for shift in shifts {
                    try await repository.calendarService.delete(ShiftEventDraft(shift))
                }
            } catch {
                errorMessage = String(localized: "Passet togs inte bort eftersom iCloud-kalendern inte kunde uppdateras: \(error.localizedDescription)")
                throw error
            }
        }

        do {
            try repository.delete(shifts)
            earningsViewModel.trackerService.invalidateCache()
        } catch {
            errorMessage = String(localized: "Passen kunde inte tas bort: \(error.localizedDescription)")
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
            includeBreak: includeBreak,
            days: days
        )
    }

    private func closeEditor() {
        isEditorPresented = false
        isDiscardConfirmationPresented = false
        editingShiftID = nil
        originalSnapshot = nil
    }
}
