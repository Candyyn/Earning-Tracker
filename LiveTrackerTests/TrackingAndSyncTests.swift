import Foundation
import SwiftData
import Testing
@testable import LiveTracker

@MainActor
@Suite(.serialized)
struct TrackingAndSyncTests {
    private let calendar = SwedishMarket.calendar

    /// Mutable clock shared with the tracker under test.
    private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private struct Dependencies {
        let viewModel: EarningsViewModel
        let calendarService: MockCalendarService
        let container: ModelContainer
        let clock: Clock
    }

    // MARK: - Live tracking

    @Test func nightShiftKeepsEarningAfterTheMonthChanges() throws {
        let start = try date(2026, 1, 31, 22)
        let deps = try makeDependencies(now: try date(2026, 2, 1, 2))
        let shift = Shift(start: start, end: try date(2026, 2, 1, 6))
        try deps.viewModel.shiftRepository.insert(shift)

        try deps.viewModel.shiftRepository.refreshShifts(referenceDate: deps.clock.now)
        deps.viewModel.trackerService.invalidateCache()

        let february = try #require(calendar.dateInterval(of: .month, for: deps.clock.now))
        let expected = deps.viewModel.calculator.breakdown(
            for: shift,
            workedUntil: deps.clock.now,
            within: february,
            calendar: calendar,
            paySettingsProvider: { deps.viewModel.settingsVM.paySettings(for: $0) }
        ).netPay
        #expect(expected > 0)
        #expect(deps.viewModel.currentEarnings == expected)
        #expect(deps.viewModel.isWorking)
        #expect(deps.viewModel.currentlyHourly > 0)
    }

    @Test func monthTotalsCountOnlyTheMonthsOwnHours() throws {
        let deps = try makeDependencies(now: try date(2026, 2, 10, 12))
        let shift = Shift(start: try date(2026, 1, 31, 22), end: try date(2026, 2, 1, 6))
        let january = try #require(calendar.dateInterval(of: .month, for: try date(2026, 1, 15, 12)))
        let february = try #require(calendar.dateInterval(of: .month, for: try date(2026, 2, 15, 12)))

        let whole = deps.viewModel.totalEarningsForShifts([shift])
        let januaryPart = deps.viewModel.totalEarningsForShifts([shift], within: january)
        let februaryPart = deps.viewModel.totalEarningsForShifts([shift], within: february)
        #expect(januaryPart > 0)
        #expect(februaryPart > 0)
        #expect(abs((januaryPart + februaryPart - whole).doubleValue) < 0.000001)
        #expect(deps.viewModel.workedHoursByType(for: [shift], within: january).total == 2)
        #expect(deps.viewModel.workedHoursByType(for: [shift], within: february).total == 6)
    }

    @Test func expectedMonthIncludesShiftsStillToComeButEarnedDoesNot() throws {
        let deps = try makeDependencies(now: try date(2026, 6, 15, 20))
        let worked = Shift(start: try date(2026, 6, 15, 8), end: try date(2026, 6, 15, 16))
        let planned = Shift(start: try date(2026, 6, 16, 8), end: try date(2026, 6, 16, 16))
        try deps.viewModel.shiftRepository.insert(worked)
        try deps.viewModel.shiftRepository.insert(planned)
        try deps.viewModel.shiftRepository.refreshShifts(referenceDate: deps.clock.now)
        deps.viewModel.trackerService.invalidateCache()

        let earned = deps.viewModel.currentEarnings
        let expected = deps.viewModel.totalEarningsForShifts(
            deps.viewModel.currentMonthShifts,
            within: deps.viewModel.shiftRepository.currentMonthInterval
        )
        #expect(earned > 0)
        #expect(earned == deps.viewModel.earningsForFullShift(worked))
        #expect(expected == earned + deps.viewModel.earningsForFullShift(planned))
    }

    // MARK: - Monthly salary

    @Test func aMonthAlwaysGivesTheFullSalaryHoweverMuchIsScheduled() throws {
        let deps = try makeSalaryDependencies(now: try date(2026, 7, 10, 12))
        let july = WorkMonth(year: 2026, month: 7).interval
        // Flat 30 % tax on 33 000.
        let net: Decimal = 23_100
        #expect(try expected(deps, july) == net)

        // One shift earns its share of July's 184 normal hours, not all of it.
        let first = Shift(start: try date(2026, 7, 1, 8), end: try date(2026, 7, 1, 16))
        try deps.viewModel.shiftRepository.insert(first)
        #expect(isClose(deps.viewModel.earningsForFullShift(first), net * 8 / 184))
        #expect(isClose(try expected(deps, july), net))

        // More hours than normal still add up to the salary.
        for day in 2...31 where !calendar.isDateInWeekend(try date(2026, 7, day, 12)) {
            try deps.viewModel.shiftRepository.insert(
                Shift(start: try date(2026, 7, day, 8), end: try date(2026, 7, day, 18))
            )
        }
        #expect(isClose(deps.viewModel.earningsForFullShift(first), net * 8 / 228))
        #expect(isClose(try expected(deps, july), net))
        #expect(isClose(deps.viewModel.totalEarningsForShifts(try shifts(deps, july), within: july), net))
    }

    @Test func obIsPaidOnTopOfTheSalary() throws {
        let deps = try makeSalaryDependencies(now: try date(2026, 7, 10, 12))
        let july = WorkMonth(year: 2026, month: 7).interval
        // Two evening hours, each a 600th of the salary.
        try deps.viewModel.shiftRepository.insert(Shift(start: try date(2026, 7, 1, 16), end: try date(2026, 7, 1, 20)))
        #expect(isClose(try expected(deps, july), 23_100 + 2 * 55 * .exact("0.7")))
    }

    @Test func aRaiseInsideAMonthSplitsTheSalaryByDays() throws {
        let deps = try makeSalaryDependencies(now: try date(2026, 7, 10, 12))
        let settings = deps.viewModel.settingsVM
        let newID = try #require(settings.createPayPeriod(referenceDate: try date(2026, 5, 10, 12)))
        settings.updateStartDate(for: newID, to: try date(2026, 6, 16, 0))
        settings.updateMonthlySalary(for: newID, to: 36_000)
        let june = WorkMonth(year: 2026, month: 6).interval
        #expect(isClose(try expected(deps, june), (16_500 + 18_000) * .exact("0.7")))
    }

    @Test func aRaiseFromADateLeavesEarlierShiftsAlone() throws {
        let deps = try makeDependencies(now: try date(2026, 7, 10, 12))
        let settings = deps.viewModel.settingsVM
        let id = try #require(settings.settings.first?.id)
        #expect(!settings.hasShifts(in: id))
        let before = Shift(start: try date(2026, 6, 30, 8), end: try date(2026, 6, 30, 16))
        let after = Shift(start: try date(2026, 7, 1, 8), end: try date(2026, 7, 1, 16))
        try deps.viewModel.shiftRepository.insert(before)
        try deps.viewModel.shiftRepository.insert(after)
        #expect(settings.hasShifts(in: id))
        let oldPay = deps.viewModel.earningsForFullShift(before)

        // Editing the draft alone changes nothing.
        let draft = try #require(settings.makeDraft(of: id))
        draft.updateHourlyRate(for: id, to: 200)
        #expect(settings.settings.first?.hourlyRate == 180)
        let edited = try #require(draft.settings.first)
        #expect(!edited.hasSamePay(as: try #require(settings.settings.first)))

        let newID = try #require(settings.changePay(for: id, to: edited, from: try date(2026, 7, 1, 12)))
        #expect(settings.settings.count == 2)
        #expect(settings.paySettings(for: after.start)?.id == newID)
        #expect(settings.settings[0].endRange == settings.settings[1].startRange)
        #expect(deps.viewModel.earningsForFullShift(before) == oldPay)
        #expect(deps.viewModel.earningsForFullShift(after) > oldPay)

        // A correction changes the whole period, and only that one.
        let fix = try #require(settings.makeDraft(of: id))
        fix.updateHourlyRate(for: id, to: 190)
        settings.correctPay(for: id, to: try #require(fix.settings.first))
        #expect(settings.settings.count == 2)
        #expect(deps.viewModel.earningsForFullShift(before) > oldPay)
        #expect(settings.settings.map(\.hourlyRate) == [190, 200])
    }

    @Test func hourlyTaxLevelFollowsTheMonthsShifts() throws {
        let deps = try makeDependencies(now: try date(2026, 7, 10, 12))
        let settings = deps.viewModel.settingsVM
        let id = try #require(settings.settings.first?.id)
        settings.updateTaxMode(for: id, to: .table)
        // Hours entered by hand no longer count for hourly pay.
        settings.updateHours(in: WorkMonth(year: 2026, month: 7), to: 300)
        let day = try date(2026, 7, 1, 8)
        let august = try date(2026, 8, 3, 8)
        let usual = try #require(settings.paySettings(for: day)).withholdingRate
        var period = try #require(settings.settings.first)
        period.recalculateRates(incomeYear: 2026)
        #expect(usual == period.withholdingRate)

        for number in 1...10 {
            try deps.viewModel.shiftRepository.insert(Shift(start: try date(2026, 7, number, 8), end: try date(2026, 7, number, 16)))
        }
        let partTime = try #require(settings.paySettings(for: day))
        #expect(partTime.expectedMonthlyHours == 80)
        #expect(partTime.withholdingRate < usual)

        for number in 11...30 {
            try deps.viewModel.shiftRepository.insert(Shift(start: try date(2026, 7, number, 8), end: try date(2026, 7, number, 16)))
        }
        #expect(try #require(settings.paySettings(for: day)).withholdingRate > usual)
        #expect(try #require(settings.paySettings(for: august)).withholdingRate == usual)
    }

    /// Otherwise last year's shifts would change on New Year's Day.
    @Test func eachShiftUsesTheTaxTableOfItsOwnYear() throws {
        let deps = try makeDependencies(now: try date(2026, 12, 31, 12))
        let settings = deps.viewModel.settingsVM
        let id = try #require(settings.settings.first?.id)
        settings.updateTaxMode(for: id, to: .table)

        for payType in [PayType.hourly, .monthly] {
            settings.updatePayType(for: id, to: payType)
            for (year, month) in [(2026, 12), (2027, 1)] {
                let applied = try #require(settings.paySettings(for: try date(year, month, 11, 12)))
                var expected = applied
                expected.recalculateRates(incomeYear: year)
                #expect(applied.withholdingRate == expected.withholdingRate)
                expected.recalculateRates(incomeYear: year == 2026 ? 2027 : 2026)
                #expect(applied.withholdingRate != expected.withholdingRate)
            }
        }
    }

    @Test func aTaxDecisionAppliesFromItsMonthUntilTheYearEnds() throws {
        let deps = try makeDependencies(now: try date(2026, 7, 10, 12))
        let settings = deps.viewModel.settingsVM
        let id = try #require(settings.settings.first?.id)
        settings.updateTaxMode(for: id, to: .table)
        func rate(_ year: Int, _ month: Int) throws -> Decimal {
            try #require(settings.paySettings(for: try date(year, month, 10, 12))).withholdingRate
        }
        let table = try rate(2026, 5)
        let nextYearsTable = try rate(2027, 1)

        settings.setTaxAdjustment(rate: .exact("0.12"), from: WorkMonth(year: 2026, month: 3))
        #expect(try rate(2026, 2) == table)
        #expect(try rate(2026, 3) == .exact("0.12"))
        #expect(try rate(2026, 12) == .exact("0.12"))
        #expect(try rate(2027, 1) == nextYearsTable)

        // A newer decision the same year takes over, also at 0 %.
        settings.setTaxAdjustment(rate: 0, from: WorkMonth(year: 2026, month: 9))
        #expect(try rate(2026, 8) == .exact("0.12"))
        #expect(try rate(2026, 9) == 0)
        #expect(settings.taxAdjustments.map(\.lastMonth.month) == [8, 12])

        // A raise leaves it alone, and it counts in what a shift gives.
        var raise = try #require(settings.settings.first)
        raise.hourlyRate = 200
        #expect(settings.changePay(for: id, to: raise, from: try date(2026, 6, 1, 0)) != nil)
        let shift = Shift(start: try date(2026, 6, 10, 8), end: try date(2026, 6, 10, 16))
        try deps.viewModel.shiftRepository.insert(shift)
        let pay = Decimal(200) * (1 + PaySettings.defaultVacationBonusRate) * 8 * .exact("0.88")
        #expect(abs((deps.viewModel.earningsForFullShift(shift) - pay).doubleValue) < 0.001)

        // A monthly salary follows it too; a fixed rate does not.
        let latest = try #require(settings.settings.last?.id)
        settings.updatePayType(for: latest, to: .monthly)
        settings.updateMonthlySalary(for: latest, to: 30_000)
        #expect(try rate(2026, 7) == .exact("0.12"))
        let draft = try #require(settings.makeDraft(of: latest))
        settings.setTaxAdjustment(rate: .exact("0.15"), from: WorkMonth(year: 2026, month: 7))
        #expect(draft.paySettings(for: try date(2026, 7, 10, 12))?.withholdingRate == .exact("0.15"))
        settings.updateTaxMode(for: latest, to: .flat)
        #expect(try rate(2026, 7) == PaySettings.defaultTaxRate)

        settings.updateTaxMode(for: latest, to: .table)
        for adjustment in settings.taxAdjustments { settings.removeTaxAdjustment(from: adjustment.firstMonth) }
        #expect(settings.taxAdjustments.isEmpty)
        #expect(settings.paySettings(for: try date(2026, 7, 10, 12))?.adjustedTaxRate == nil)
    }

    @Test func aBackdatedWageKeepsTaxAndLaterPeriods() throws {
        let deps = try makeDependencies(now: try date(2026, 7, 10, 12))
        let settings = deps.viewModel.settingsVM
        let id = try #require(settings.settings.first?.id)
        settings.updateTaxMode(for: id, to: .flat)
        var wage = try #require(settings.settings.first)
        wage.hourlyRate = 220
        #expect(settings.addWage(wage, from: try date(2026, 9, 1, 0)) != nil)
        wage.hourlyRate = 200
        wage.taxMode = .table
        #expect(settings.addWage(wage, from: try date(2026, 4, 1, 0)) != nil)

        #expect(settings.settings.map(\.hourlyRate) == [180, 200, 220])
        #expect(settings.settings.allSatisfy { $0.taxMode == .flat })
        #expect(settings.settings[1].endRange == settings.settings[2].startRange)
        // The same day twice would leave an empty period.
        #expect(settings.addWage(wage, from: try date(2026, 4, 1, 9)) == nil)
        #expect(settings.settings.count == 3)
    }

    @Test func salaryCountsInMonthsOffForTheTaxForecast() throws {
        let now = try date(2026, 7, 10, 12)
        let deps = try makeSalaryDependencies(now: now)
        try deps.viewModel.shiftRepository.insert(Shift(start: try date(2026, 5, 4, 8), end: try date(2026, 5, 4, 16)))
        let refund = TaxRefundViewModel(earningsViewModel: deps.viewModel, now: now)
        refund.load()
        // May, June and July; nothing before the first shift or after now.
        #expect(refund.forecast?.trackedMonthCount == 3)
        #expect(isClose(try #require(refund.forecast).earnings.grossPay, 99_000))
    }

    @Test func normalWorkingDaysLeaveOutHolidays() {
        let expected = [1: 20, 2: 20, 3: 22, 4: 20, 5: 19, 6: 21, 7: 23, 12: 20]
        for (month, days) in expected {
            #expect(SwedishWorkdays.count(in: WorkMonth(year: 2026, month: month).interval) == days, "month \(month)")
        }
    }

    private func makeSalaryDependencies(now: Date) throws -> Dependencies {
        let deps = try makeDependencies(now: now)
        let settings = deps.viewModel.settingsVM
        let id = try #require(settings.settings.first?.id)
        settings.updatePayType(for: id, to: .monthly)
        settings.updateMonthlySalary(for: id, to: 33_000)
        settings.updateTaxMode(for: id, to: .flat)
        return deps
    }

    private func shifts(_ deps: Dependencies, _ month: DateInterval) throws -> [Shift] {
        try deps.viewModel.shifts(from: month.start, to: month.end)
    }

    private func expected(_ deps: Dependencies, _ month: DateInterval) throws -> Decimal {
        deps.viewModel.expectedEarnings(for: try shifts(deps, month), in: month)
    }

    private func isClose(_ lhs: Decimal, _ rhs: Decimal) -> Bool {
        abs((lhs - rhs).doubleValue) < 0.001
    }

    @Test func hourlyRateIsZeroBetweenShifts() throws {
        let deps = try makeDependencies(now: try date(2026, 6, 15, 20))
        try deps.viewModel.shiftRepository.insert(Shift(start: try date(2026, 6, 15, 8), end: try date(2026, 6, 15, 16)))
        deps.viewModel.trackerService.invalidateCache()

        #expect(!deps.viewModel.isWorking)
        #expect(deps.viewModel.currentlyHourly == 0)
        #expect(deps.viewModel.currentEarnings > 0)
    }

    @Test func cachedTicksMatchAFullRecalculation() throws {
        let deps = try makeDependencies(now: try date(2026, 6, 15, 16))
        let shift = Shift(
            start: try date(2026, 6, 15, 14),
            end: try date(2026, 6, 15, 23),
            breakStart: try date(2026, 6, 15, 18, 30),
            breakEnd: try date(2026, 6, 15, 19)
        )
        try deps.viewModel.shiftRepository.insert(shift)
        deps.viewModel.trackerService.invalidateCache()

        // Step across the 18:00 OB change and through the unpaid break; each
        // tick reuses the cached stretch where it can.
        var tick = deps.clock.now
        let end = try date(2026, 6, 15, 22, 59)
        while tick < end {
            tick = tick.addingTimeInterval(7 * 60 + 13)
            deps.clock.now = min(tick, end)
            deps.viewModel.trackerService.refresh()

            let direct = deps.viewModel.calculator.breakdown(
                for: shift,
                workedUntil: deps.clock.now,
                within: deps.viewModel.shiftRepository.currentMonthInterval,
                calendar: calendar,
                paySettingsProvider: { deps.viewModel.settingsVM.paySettings(for: $0) }
            ).netPay
            #expect(abs((deps.viewModel.currentEarnings - direct).doubleValue) < 0.0001)
        }
    }

    // MARK: - Sync queue

    @Test func syncRequestedDuringASyncRunsOnceMoreAfterIt() async throws {
        let service = MockCalendarService(authorizationStatus: .fullAccess)
        let coordinator = CalendarSyncCoordinator(calendarService: service, defaults: makeDefaults())
        try await coordinator.connect()
        var runs = 0

        let firstSync = Task {
            try await coordinator.performSync {
                runs += 1
                if runs == 1 {
                    try await Task.sleep(for: .milliseconds(200))
                }
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        coordinator.requestSync(after: .milliseconds(1)) {
            Issue.record("A request during a sync reruns the running sync instead.")
        }
        coordinator.requestSync(after: .milliseconds(1)) {}
        try await firstSync.value
        await coordinator.waitUntilIdle()

        #expect(runs == 2)
        #expect(coordinator.state == .connected)
    }

    /// A sync between the calendar's copy and the local one would find a shift
    /// it does not know and add it a second time.
    @Test func aSyncWaitsUntilASavedShiftIsStoredLocally() async throws {
        let now = try date(2026, 6, 15, 9)
        let deps = try makeDependencies(now: now)
        try await deps.viewModel.calendarSync.connect()
        deps.calendarService.saveDuration = .milliseconds(200)
        let editor = ShiftEditorViewModel(earningsViewModel: deps.viewModel, now: { now })
        editor.presentNewShift()

        let saving = Task { await editor.save() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(deps.calendarService.saveCallCount == 1)
        var shiftsSeenBySync: Int?
        try await deps.viewModel.calendarSync.performSync {
            shiftsSeenBySync = try deps.container.mainContext.fetchCount(FetchDescriptor<Shift>())
        }
        await saving.value

        #expect(shiftsSeenBySync == 1)
        #expect(editor.errorMessage == nil)
        #expect(deps.viewModel.calendarSync.state == .connected)
    }

    @Test func disconnectingDuringASyncStaysDisconnected() async throws {
        let service = MockCalendarService(authorizationStatus: .fullAccess)
        let coordinator = CalendarSyncCoordinator(calendarService: service, defaults: makeDefaults())
        try await coordinator.connect()

        let sync = Task {
            try await coordinator.performSync { try await Task.sleep(for: .milliseconds(100)) }
        }
        try await Task.sleep(for: .milliseconds(20))
        // Opening Settings mid-sync refreshes the state and must not hide the sync.
        coordinator.refreshAuthorizationState()
        #expect(coordinator.state == .syncing)

        coordinator.disconnect()
        try await sync.value
        #expect(coordinator.state == .disconnected)
    }

    // MARK: - Calendar choice

    @Test func calendarsWithTheSameTitleCanBeSwitchedBetween() async throws {
        let deps = try makeDependencies(now: try date(2026, 6, 15, 9))
        deps.calendarService.calendars.append(
            CalendarChoice(id: "second", title: "Arbetspass", accountTitle: "iCloud")
        )
        try await deps.viewModel.connectCalendar()

        try await deps.viewModel.selectCalendar(identifier: "second")

        #expect(deps.viewModel.calendarSync.selectedCalendarIdentifier == "second")
    }

    @Test func switchingCalendarsUploadsShiftsToTheNewOne() async throws {
        let deps = try makeDependencies(now: try date(2026, 6, 15, 9))
        deps.calendarService.calendars.append(
            CalendarChoice(id: "work", title: "Jobb", accountTitle: "iCloud")
        )
        try await deps.viewModel.connectCalendar()
        let shift = Shift(
            start: try date(2026, 6, 16, 8),
            end: try date(2026, 6, 16, 16),
            calendarEventId: "event-in-old-calendar",
            calendarSyncIdentifier: "livetracker:old"
        )
        try deps.viewModel.shiftRepository.insert(shift)

        try await deps.viewModel.selectCalendar(identifier: "work")

        #expect(deps.viewModel.calendarSync.selectedCalendarTitle == "Jobb")
        #expect(!deps.calendarService.calendarChanged)
        let shifts = try deps.container.mainContext.fetch(FetchDescriptor<Shift>())
        #expect(shifts.count == 1)
        #expect(shifts[0].calendarEventId == "mock-event-\(shift.id.uuidString)")
    }

    @Test func unchosenCalendarIsReportedAsNeedingAChoice() async throws {
        let service = MockCalendarService(authorizationStatus: .fullAccess)
        service.selectedCalendarTitle = nil
        service.selectedCalendarIdentifier = nil
        let coordinator = CalendarSyncCoordinator(calendarService: service, defaults: makeDefaults())
        try await coordinator.connect()
        #expect(coordinator.needsCalendarChoice)

        try await coordinator.selectCalendar(identifier: "mock-calendar")
        #expect(!coordinator.needsCalendarChoice)
    }

    // MARK: - Helpers

    private func makeDependencies(now: Date) throws -> Dependencies {
        let container = try ModelContainer(
            for: Shift.self, PayPeriodRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let calendarService = MockCalendarService()
        let defaults = makeDefaults()
        let settings = SettingsViewModel(defaults: defaults)
        if let id = settings.settings.first?.id {
            settings.updateHourlyRate(for: id, to: 180)
        }
        let holidays = HolidayService()
        let repository = ShiftRepository(
            modelContext: container.mainContext,
            holidayService: holidays,
            calendarService: calendarService
        )
        let calculator = EarningsCalculator(holidayService: holidays)
        let clock = Clock(now)
        let tracker = EarningsTrackerService(
            shiftRepository: repository,
            calculator: calculator,
            settingsVM: settings,
            calendar: calendar,
            now: { clock.now }
        )
        let coordinator = CalendarSyncCoordinator(calendarService: calendarService, defaults: defaults)
        let viewModel = EarningsViewModel(
            settingsVM: settings,
            shiftRepository: repository,
            trackerService: tracker,
            calculator: calculator,
            calendarSync: coordinator
        )
        try repository.refreshShifts(referenceDate: now)
        return Dependencies(viewModel: viewModel, calendarService: calendarService, container: container, clock: clock)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "TrackingAndSyncTests.\(UUID().uuidString)")!
    }
}
