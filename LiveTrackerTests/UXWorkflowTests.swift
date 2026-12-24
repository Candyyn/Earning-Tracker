import Foundation
import SwiftData
import Testing
@testable import LiveTracker

@MainActor
@Suite(.serialized)
struct UXWorkflowTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    @Test func payPeriodCreationAndDeletionKeepRangesContinuous() throws {
        let defaults = makeDefaults()
        let viewModel = SettingsViewModel(defaults: defaults)
        let originalID = try #require(viewModel.settings.first?.id)
        let originalEnd = try #require(viewModel.settings.first?.endRange)
        viewModel.updateHourlyRate(for: originalID, to: 200)

        let referenceDate = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15)))
        let newID = try #require(viewModel.createPayPeriod(referenceDate: referenceDate, calendar: calendar))
        let newPeriod = try #require(viewModel.settings.first(where: { $0.id == newID }))
        let previousPeriod = try #require(viewModel.settings.first(where: { $0.id == originalID }))

        #expect(calendar.component(.month, from: newPeriod.startRange) == 7)
        #expect(previousPeriod.endRange == newPeriod.startRange)
        #expect(newPeriod.endRange == originalEnd)
        #expect(newPeriod.hourlyRate == 200)

        viewModel.deletePayPeriod(id: newID)

        #expect(viewModel.settings.count == 1)
        #expect(viewModel.settings[0].endRange == originalEnd)
    }

    @Test func hourlyRateChangesRecalculateReadOnlyRates() throws {
        let viewModel = SettingsViewModel(defaults: makeDefaults())
        let id = try #require(viewModel.settings.first?.id)

        viewModel.updateHourlyRate(for: id, to: 180)
        let setting = try #require(viewModel.settings.first)

        #expect(setting.dayRate > 0)
        #expect(setting.eveningRate > setting.dayRate)
        #expect(setting.nightRate > setting.eveningRate)
        #expect(setting.holidayRateB > setting.holidayRateA)
    }

    @Test func customTaxAndVacationRatesRecalculateAndCopyToNewPeriod() throws {
        let viewModel = SettingsViewModel(defaults: makeDefaults())
        let id = try #require(viewModel.settings.first?.id)
        viewModel.updateHourlyRate(for: id, to: 200)
        viewModel.updateTaxMode(for: id, to: .flat)
        viewModel.updateRate(\.taxRate, for: id, to: .exact("0.25"))
        viewModel.updateRate(\.vacationBonusRate, for: id, to: .exact("0.12"))

        let setting = try #require(viewModel.settings.first)
        #expect(setting.dayRate == 168)

        let referenceDate = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15)))
        let newID = try #require(viewModel.createPayPeriod(referenceDate: referenceDate, calendar: calendar))
        let newPeriod = try #require(viewModel.settings.first(where: { $0.id == newID }))
        #expect(newPeriod.taxMode == .flat)
        #expect(newPeriod.taxRate == .exact("0.25"))
        #expect(newPeriod.vacationBonusRate == .exact("0.12"))
    }

    @Test func unreadablePaySettingsAreBackedUpBeforeDefaultsOverwriteThem() throws {
        let defaults = makeDefaults()
        let corrupt = Data("not json".utf8)
        defaults.set(corrupt, forKey: "PaySettings")

        let viewModel = SettingsViewModel(defaults: defaults)
        #expect(viewModel.persistenceError != nil)
        let id = try #require(viewModel.settings.first?.id)
        viewModel.updateHourlyRate(for: id, to: 150)

        #expect(defaults.data(forKey: SettingsViewModel.unreadableBackupKey) == corrupt)
    }

    @Test func calendarSyncRequiresExplicitOptIn() async throws {
        let service = MockCalendarService()
        let coordinator = CalendarSyncCoordinator(calendarService: service, defaults: makeDefaults())
        var operationCount = 0

        try await coordinator.performSync {
            operationCount += 1
        }
        #expect(operationCount == 0)
        #expect(coordinator.state == .disconnected)

        try await coordinator.connect()
        try await coordinator.performSync {
            operationCount += 1
        }

        #expect(operationCount == 1)
        #expect(coordinator.state == .connected)
    }

    @Test func shiftEditorValidatesPresetsAndDirtyState() throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 9)))
        let dependencies = try makeDependencies(now: now)
        let editor = ShiftEditorViewModel(
            earningsViewModel: dependencies.viewModel,
            calendar: calendar,
            now: { now }
        )

        editor.presentNewShift()
        #expect(editor.isValid)
        #expect(!editor.isDirty)

        editor.applyPreset(startHour: 22, endHour: 7, breakStartHour: nil, breakEndHour: nil)
        #expect(editor.end > editor.start)
        #expect(editor.isDirty)

        editor.includeBreak = true
        editor.breakStart = editor.end
        editor.breakEnd = editor.start
        #expect(!editor.isValid)
        #expect(editor.validationMessage != nil)
    }

    @Test func newShiftStartsTodayInTheCurrentMonthAndOnTheFirstInOthers() throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 9)))
        let dependencies = try makeDependencies(now: now)
        let editor = ShiftEditorViewModel(
            earningsViewModel: dependencies.viewModel,
            calendar: calendar,
            now: { now }
        )

        editor.presentNewShift(in: editor.selectedMonth)
        #expect(editor.start == now)

        editor.changeMonth(by: 1)
        editor.presentNewShift(in: editor.selectedMonth)
        #expect(editor.start == calendar.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 9)))
    }

    @Test func newShiftRepeatsTheLatestShiftsTimes() throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 14, minute: 37)))
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date? {
            calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))
        }
        let dependencies = try makeDependencies(now: now)
        let editor = ShiftEditorViewModel(earningsViewModel: dependencies.viewModel, calendar: calendar, now: { now })

        // Without shifts it starts on a round time.
        editor.presentNewShift()
        #expect(editor.start == date(15, 14, 30))
        #expect(editor.isValid)

        let night = Shift(
            start: try #require(date(10, 22)), end: try #require(date(11, 7)),
            breakStart: date(11, 2), breakEnd: date(11, 2, 30), breakPaid: true
        )
        try dependencies.viewModel.shiftRepository.insert(night)
        editor.presentNewShift()
        #expect(editor.start == date(15, 22))
        #expect(editor.end == date(16, 7))
        #expect(editor.includeBreak && editor.breakPaid)
        #expect(editor.breakStart == date(16, 2))
        #expect(editor.breakEnd == date(16, 2, 30))
        #expect(editor.isValid && !editor.isDirty)
    }

    /// Wednesday 17 June 2026, with a night shift 22-07 and a break at 02.
    private func makeNightEditor() throws -> (
        editor: ShiftEditorViewModel, viewModel: EarningsViewModel, calendarService: MockCalendarService, container: ModelContainer
    ) {
        let now = try #require(june(17, 9))
        let dependencies = try makeDependencies(now: now)
        let editor = ShiftEditorViewModel(earningsViewModel: dependencies.viewModel, calendar: calendar, now: { now })
        editor.presentNewShift()
        editor.applyPreset(startHour: 22, endHour: 7, breakStartHour: nil, breakEndHour: nil)
        editor.includeBreak = true
        editor.setBreakStart(timeOf: try #require(june(17, 2)))
        editor.setBreakEnd(timeOf: try #require(june(17, 3)))
        return (editor, dependencies.viewModel, dependencies.calendarService, dependencies.container)
    }

    private func june(_ day: Int, _ hour: Int = 0) -> Date? {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour))
    }

    private func days(_ numbers: Int...) -> Set<Date> {
        Set(numbers.compactMap { june($0) })
    }

    @Test func aNewShiftIsSavedOnEveryChosenDay() async throws {
        let (editor, viewModel, _, container) = try makeNightEditor()
        // Also a day before the one the form started on.
        editor.selectDays(days(16, 17, 24))
        #expect(editor.start == june(16, 22))
        #expect(editor.newShiftCount == 3)
        #expect(editor.isValid && editor.isDirty)

        await editor.save()

        let shifts = try viewModel.shiftRepository.shifts(from: june(1)!, to: june(30)!)
        #expect(shifts.map(\.start) == [june(16, 22), june(17, 22), june(24, 22)])
        #expect(shifts.map(\.end) == [june(17, 7), june(18, 7), june(25, 7)])
        #expect(shifts.map(\.breakStart) == [june(17, 2), june(18, 2), june(25, 2)])
        #expect(shifts.map(\.breakEnd) == [june(17, 3), june(18, 3), june(25, 3)])
        #expect(shifts.allSatisfy { $0.dominantShiftType != nil })
        #expect(!editor.isEditorPresented)
        withExtendedLifetime(container) {}
    }

    @Test func daysWithAnOverlappingShiftAreSkipped() async throws {
        let (editor, viewModel, _, container) = try makeNightEditor()
        // Ends 23:00 on the 17th, so it overlaps that night but not the 16th's.
        try viewModel.shiftRepository.insert(Shift(start: june(17, 15)!, end: june(17, 23)!))
        editor.selectDays(days(16, 17, 18))
        #expect(editor.skippedDays == [june(17)])
        #expect(editor.newShiftCount == 2)

        await editor.save()
        #expect(try viewModel.shiftRepository.shifts(from: june(1)!, to: june(30)!).count == 3)

        // Nothing is left to add the second time.
        editor.presentNewShift()
        editor.selectDays(days(16, 18))
        #expect(!editor.isValid)
        editor.selectDays([])
        #expect(!editor.isValid)
        withExtendedLifetime(container) {}
    }

    @Test func repeatingAWeekCopiesOnlyItsLastDays() throws {
        let (editor, _, _, container) = try makeNightEditor()
        editor.selectDays(days(8, 16, 18))
        editor.repeatLastWeek()
        #expect(editor.days == days(8, 16, 18, 23, 25))
        editor.repeatLastWeek()
        #expect(editor.days.count == 7)
        #expect(SwedishMarket.calendar.firstWeekday == 2)
        withExtendedLifetime(container) {}
    }

    @Test func severalDaysKeepTheirTimeOfDayWhenTheClocksChange() async throws {
        let calendar = SwedishMarket.calendar
        func date(_ day: Int, _ hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour))!
        }
        let dependencies = try makeDependencies(now: date(27, 8))
        let editor = ShiftEditorViewModel(earningsViewModel: dependencies.viewModel, calendar: calendar, now: { date(27, 8) })
        editor.presentNewShift()
        editor.selectDays([date(27), date(30)])
        await editor.save()

        let shifts = try dependencies.viewModel.shiftRepository.shifts(from: date(1), to: date(31))
        #expect(shifts.map(\.start) == [date(27, 8), date(30, 8)])
        #expect(shifts.map(\.end) == [date(27, 16), date(30, 16)])
    }

    @Test func onlyTheTimeChangesWithSeveralDays() throws {
        let (editor, _, _, container) = try makeNightEditor()
        editor.selectDays(days(17, 18))
        #expect(editor.endsNextDay)
        editor.setStart(timeOf: june(1, 6)!)
        editor.setEnd(timeOf: june(1, 14)!)
        #expect(editor.start == june(17, 6))
        #expect(editor.end == june(17, 14))
        #expect(!editor.endsNextDay)
        #expect(editor.days == days(17, 18))

        // One day is an ordinary shift again, and follows its date.
        editor.selectDays(days(18))
        #expect(!editor.hasSeveralDays)
        editor.start = june(20, 6)!
        #expect(editor.days == days(20))
        withExtendedLifetime(container) {}
    }

    @Test func aCalendarFailureHalfwayKeepsTheRemainingDays() async throws {
        let (editor, viewModel, calendarService, container) = try makeNightEditor()
        try await viewModel.calendarSync.connect()
        calendarService.saveError = CalendarTestError.saveFailed
        calendarService.savesBeforeError = 1
        editor.selectDays(days(17, 18, 19))

        await editor.save()
        #expect(editor.errorMessage != nil)
        #expect(editor.isEditorPresented)
        #expect(editor.days == days(18, 19))

        calendarService.saveError = nil
        await editor.save()
        let shifts = try viewModel.shiftRepository.shifts(from: june(1)!, to: june(30)!)
        #expect(shifts.map(\.start) == [june(17, 22), june(18, 22), june(19, 22)])
        #expect(shifts.allSatisfy { $0.calendarEventId != nil })
        #expect(!editor.isEditorPresented)
        withExtendedLifetime(container) {}
    }

    @Test func repositoryRefreshesWhenTheCalendarMonthChanges() throws {
        let june = try #require(calendar.date(
            from: DateComponents(year: 2026, month: 6, day: 15)
        ))
        let july = try #require(calendar.date(
            from: DateComponents(year: 2026, month: 7, day: 1)
        ))
        let dependencies = try makeDependencies(now: june)
        let repository = dependencies.viewModel.shiftRepository

        let initialRefresh = try repository.refreshShiftsIfMonthChanged(
            referenceDate: june,
            calendar: calendar
        )
        let repeatedRefresh = try repository.refreshShiftsIfMonthChanged(
            referenceDate: june,
            calendar: calendar
        )
        let nextMonthRefresh = try repository.refreshShiftsIfMonthChanged(
            referenceDate: july,
            calendar: calendar
        )

        #expect(initialRefresh)
        #expect(!repeatedRefresh)
        #expect(nextMonthRefresh)
    }

    @Test func failedCalendarSavePreservesTheExistingEventIdentifier() async throws {
        let now = try #require(calendar.date(
            from: DateComponents(year: 2026, month: 6, day: 15, hour: 9)
        ))
        let dependencies = try makeDependencies(now: now)
        try await dependencies.viewModel.calendarSync.connect()

        let shift = Shift(
            start: now,
            end: now.addingTimeInterval(8 * 60 * 60),
            calendarEventId: "existing-event"
        )
        try dependencies.viewModel.shiftRepository.insert(shift)

        let editor = ShiftEditorViewModel(
            earningsViewModel: dependencies.viewModel,
            calendar: calendar,
            now: { now }
        )
        editor.edit(shift)
        let originalEnd = shift.end
        editor.end = editor.end.addingTimeInterval(60 * 60)
        dependencies.calendarService.saveError = CalendarTestError.saveFailed

        await editor.save()

        #expect(shift.calendarEventId == "existing-event")
        #expect(shift.end == originalEnd)
        #expect(editor.errorMessage != nil)
        #expect(editor.isEditorPresented)
    }

    @Test func calendarSyncMatchesCrossBoundaryShiftByStableIdentifier() async throws {
        let intervalStart = try #require(calendar.date(
            from: DateComponents(year: 2026, month: 6, day: 1)
        ))
        let shiftStart = try #require(calendar.date(byAdding: .hour, value: -2, to: intervalStart))
        let shiftEnd = try #require(calendar.date(byAdding: .hour, value: 6, to: intervalStart))
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Shift.self, PayPeriodRecord.self, configurations: configuration)
        let existing = Shift(
            start: shiftStart,
            end: shiftEnd,
            calendarEventId: "old-event",
            calendarSyncIdentifier: "eventkit:stable"
        )
        container.mainContext.insert(existing)
        try container.mainContext.save()

        let fetched = CalendarShift(
            id: UUID(),
            start: shiftStart,
            end: shiftEnd.addingTimeInterval(3600),
            breakStart: nil,
            breakEnd: nil,
            breakPaid: false,
            calendarEventID: "new-event",
            syncIdentifier: "eventkit:stable",
            revision: "revision-2"
        )
        let record = ShiftSyncRecord(
            calendarShift: fetched,
            dominantShiftType: .night
        )
        let actor = ShiftSyncActor(modelContainer: container)

        try await actor.syncCalendarShifts(
            [record],
            from: intervalStart,
            to: try #require(calendar.date(byAdding: .month, value: 1, to: intervalStart))
        )

        let shifts = try container.mainContext.fetch(FetchDescriptor<Shift>())
        #expect(shifts.count == 1)
        #expect(shifts[0].id == existing.id)
        #expect(shifts[0].calendarEventId == "new-event")
        #expect(shifts[0].calendarRevision == "revision-2")
    }

    @Test func calendarAbsenceRequiresTheGracePeriodBeforeDeletion() async throws {
        let start = try #require(calendar.date(
            from: DateComponents(year: 2026, month: 6, day: 1)
        ))
        let end = try #require(calendar.date(byAdding: .month, value: 1, to: start))
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Shift.self, PayPeriodRecord.self, configurations: configuration)
        let existing = Shift(
            start: start.addingTimeInterval(3600),
            end: start.addingTimeInterval(8 * 3600),
            calendarEventId: "calendar-event",
            calendarSyncIdentifier: "livetracker:missing"
        )
        container.mainContext.insert(existing)
        try container.mainContext.save()
        let actor = ShiftSyncActor(modelContainer: container)

        try await actor.syncCalendarShifts([], from: start, to: end, observedAt: start)

        var shifts = try container.mainContext.fetch(FetchDescriptor<Shift>())
        #expect(shifts.count == 1)
        #expect(shifts[0].calendarMissingSince == start)

        // Still missing a few minutes later: an iCloud refresh may be in progress.
        try await actor.syncCalendarShifts(
            [],
            from: start,
            to: end,
            observedAt: start.addingTimeInterval(5 * 60)
        )
        shifts = try container.mainContext.fetch(FetchDescriptor<Shift>())
        #expect(shifts.count == 1)

        try await actor.syncCalendarShifts(
            [],
            from: start,
            to: end,
            observedAt: start.addingTimeInterval(ShiftSyncActor.missingGracePeriod)
        )

        shifts = try container.mainContext.fetch(FetchDescriptor<Shift>())
        #expect(shifts.isEmpty)
    }

    @Test func synchronizationPullsICloudBeforeUploadingLocalDrafts() async throws {
        let now = try #require(calendar.date(
            from: DateComponents(year: 2026, month: 6, day: 15, hour: 9)
        ))
        let dependencies = try makeDependencies(now: now)
        let draft = Shift(start: now, end: now.addingTimeInterval(8 * 3600))
        try dependencies.viewModel.shiftRepository.insert(draft)

        try await dependencies.viewModel.connectCalendar()

        #expect(dependencies.calendarService.operationLog == ["fetch", "save"])
        #expect(draft.calendarEventId != nil)
    }

    @Test func breakTimesStayInsideOvernightAndMovedShifts() throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 9)))
        let dependencies = try makeDependencies(now: now)
        let editor = ShiftEditorViewModel(
            earningsViewModel: dependencies.viewModel,
            calendar: calendar,
            now: { now }
        )
        editor.presentNewShift()
        editor.applyPreset(startHour: 22, endHour: 7, breakStartHour: nil, breakEndHour: nil)
        editor.includeBreak = true

        // The picker hands back 02:00 on whatever day it last showed.
        let twoAM = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 2)))
        let threeAM = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 3)))
        editor.setBreakStart(timeOf: twoAM)
        editor.setBreakEnd(timeOf: threeAM)

        #expect(editor.isValid)
        #expect(editor.breakStart == editor.start.addingTimeInterval(4 * 3600))
        #expect(editor.breakEnd == editor.start.addingTimeInterval(5 * 3600))

        // Moving the whole shift a day later carries the break along.
        editor.start = editor.start.addingTimeInterval(24 * 3600)
        editor.end = editor.end.addingTimeInterval(24 * 3600)
        #expect(editor.isValid)
        #expect(editor.breakStart == editor.start.addingTimeInterval(4 * 3600))
    }

    @Test func savingDuringARunningSyncWaitsInsteadOfFailing() async throws {
        let now = try #require(calendar.date(
            from: DateComponents(year: 2026, month: 6, day: 15, hour: 9)
        ))
        let dependencies = try makeDependencies(now: now)
        let coordinator = dependencies.viewModel.calendarSync
        try await coordinator.connect()
        let editor = ShiftEditorViewModel(
            earningsViewModel: dependencies.viewModel,
            calendar: calendar,
            now: { now }
        )
        editor.presentNewShift()

        let sync = Task {
            try await coordinator.performSync {
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        await Task.yield()
        await editor.save()
        try await sync.value

        #expect(editor.errorMessage == nil)
        #expect(dependencies.calendarService.saveCallCount == 1)
        #expect(!editor.isEditorPresented)
    }

    @Test func newlyCreatedCalendarReuploadsLinkedShiftsInsteadOfDeletingThem() async throws {
        let now = try #require(calendar.date(
            from: DateComponents(year: 2026, month: 6, day: 15, hour: 9)
        ))
        let dependencies = try makeDependencies(now: now)
        let linked = Shift(
            start: now,
            end: now.addingTimeInterval(8 * 3600),
            calendarEventId: "event-in-old-calendar",
            calendarSyncIdentifier: "livetracker:old"
        )
        try dependencies.viewModel.shiftRepository.insert(linked)
        dependencies.calendarService.calendarChanged = true

        try await dependencies.viewModel.connectCalendar()

        let shifts = try dependencies.container.mainContext.fetch(FetchDescriptor<Shift>())
        #expect(shifts.count == 1)
        #expect(shifts[0].calendarEventId == "mock-event-\(linked.id.uuidString)")
        #expect(shifts[0].calendarMissingSince == nil)
        #expect(!dependencies.calendarService.calendarChanged)
        #expect(dependencies.calendarService.operationLog == ["fetch", "save"])
    }

    private func makeDependencies(now: Date) throws -> (
        viewModel: EarningsViewModel,
        calendarService: MockCalendarService,
        container: ModelContainer
    ) {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Shift.self, PayPeriodRecord.self, configurations: configuration)
        let calendarService = MockCalendarService()
        let defaults = makeDefaults()
        let settings = SettingsViewModel(defaults: defaults)
        let holidays = HolidayService()
        let repository = ShiftRepository(
            modelContext: container.mainContext,
            holidayService: holidays,
            calendarService: calendarService
        )
        let calculator = EarningsCalculator(holidayService: holidays)
        let tracker = EarningsTrackerService(
            shiftRepository: repository,
            calculator: calculator,
            settingsVM: settings,
            calendar: calendar,
            now: { now }
        )
        let coordinator = CalendarSyncCoordinator(calendarService: calendarService, defaults: defaults)
        let viewModel = EarningsViewModel(
            settingsVM: settings,
            shiftRepository: repository,
            trackerService: tracker,
            calculator: calculator,
            calendarSync: coordinator
        )
        // ModelContext does not retain its container; keep it alive for the test.
        return (viewModel, calendarService, container)
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "LiveTrackerTests.\(UUID().uuidString)")!
    }
}

private enum CalendarTestError: Error {
    case saveFailed
}

extension SettingsViewModel {
    /// Splits the pay at the start of the month after `referenceDate`, or
    /// after the latest period, keeping the same wage.
    func createPayPeriod(referenceDate: Date = .now, calendar: Calendar = SwedishMarket.calendar) -> UUID? {
        guard let latest = settings.max(by: { $0.startRange < $1.startRange }),
              let month = calendar.dateInterval(of: .month, for: max(referenceDate, latest.startRange)) else { return nil }
        return addWage(latest, from: month.end, calendar: calendar)
    }
}
