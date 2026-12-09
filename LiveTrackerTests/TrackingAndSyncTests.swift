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

    // MARK: - Calendar choice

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
