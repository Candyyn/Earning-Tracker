import Foundation
import Observation
import SwiftData

@Observable
@MainActor
final class EarningsViewModel {
    let settingsVM: SettingsViewModel
    let shiftRepository: ShiftRepository
    let trackerService: EarningsTrackerService
    let calculator: EarningsCalculating
    let calendarSync: CalendarSyncCoordinator
    
    var currentEarnings: Decimal { trackerService.currentEarnings }
    var currentlyHourly: Decimal { trackerService.currentlyHourly }
    var currentShiftType: ShiftType { trackerService.currentShiftType }
    var isWorking: Bool { trackerService.isWorking }
    var currentMonthShifts: [Shift] { shiftRepository.currentMonthShifts }
    var errorMessage: String?

    private var hasStarted = false
    private let legacyDefaults: UserDefaults
    
    init(
        settingsVM: SettingsViewModel,
        shiftRepository: ShiftRepository,
        trackerService: EarningsTrackerService,
        calculator: EarningsCalculating,
        calendarSync: CalendarSyncCoordinator,
        legacyDefaults: UserDefaults = .standard
    ) {
        self.settingsVM = settingsVM
        self.shiftRepository = shiftRepository
        self.trackerService = trackerService
        self.calculator = calculator
        self.calendarSync = calendarSync
        self.legacyDefaults = legacyDefaults
        settingsVM.setSchedule(
            hours: { [weak self] in self?.scheduledHours(in: $0) ?? 0 },
            revision: { [weak shiftRepository] in shiftRepository?.revision ?? 0 }
        )
        calendarSync.setCalendarChangeHandler { [weak self] in
            self?.scheduleCalendarRefresh()
        }
    }
    
    var modelContext: ModelContext {
        shiftRepository.modelContext
    }
    
    // MARK: - Initial Migration (Legacy)
    
    func start() {
        if !hasStarted {
            hasStarted = true
            do {
                try migrateUserDefaultsToSwiftDataIfNeeded()
                try refreshShifts()
            } catch {
                errorMessage = String(localized: "Dina sparade pass kunde inte läsas: \(error.localizedDescription)")
            }
        }
        trackerService.startTimer()
    }

    func stop() {
        trackerService.stopTimer()
    }

    private func migrateUserDefaultsToSwiftDataIfNeeded() throws {
        guard let data = legacyDefaults.data(forKey: "Shifts") else { return }

        let decoded = try JSONDecoder().decode([LegacyShift].self, from: data)
        let descriptor = FetchDescriptor<Shift>()
        let existingCount = try modelContext.fetchCount(descriptor)

        if existingCount == 0 {
            for legacyShift in decoded {
                let newShift = Shift(
                    id: legacyShift.id,
                    start: legacyShift.start,
                    end: legacyShift.end,
                    breakStart: legacyShift.breakStart,
                    breakEnd: legacyShift.breakEnd,
                    breakPaid: legacyShift.breakPaid,
                    calendarEventId: legacyShift.calendarEventId
                )
                modelContext.insert(newShift)
            }
            try modelContext.save()
        }
        legacyDefaults.removeObject(forKey: "Shifts")
    }
    
    // MARK: - Shift Management
    
    func refreshShifts() throws {
        try shiftRepository.refreshShifts()
        trackerService.invalidateCache()
    }
    
    func importCalendarShifts(referenceDate: Date = .now) async throws {
        try await shiftRepository.importCalendarShifts(referenceDate: referenceDate)
        trackerService.invalidateCache()
    }

    func connectCalendar() async throws {
        try await calendarSync.connect()
        try await synchronizeCalendarIfEnabled()
    }

    func synchronizeCalendarIfEnabled(referenceDate: Date = .now) async throws {
        try await calendarSync.performSync { [self] in
            try await synchronizeOnce(referenceDate: referenceDate)
        }
    }

    private func synchronizeOnce(referenceDate: Date) async throws {
        // iCloud is read first. Local-only records are drafts and may be
        // appended only after the authoritative snapshot has been applied.
        try await importCalendarShifts(referenceDate: referenceDate)
        let exported = try await shiftRepository.exportUnsyncedCalendarShifts(
            referenceDate: referenceDate
        )
        if exported > 0 {
            trackerService.invalidateCache()
        }
    }

    private func scheduleCalendarRefresh() {
        calendarSync.requestSync { [weak self] in
            try await self?.synchronizeOnce(referenceDate: .now)
        }
    }

    /// Switches the shifts calendar and syncs with it straight away.
    func selectCalendar(identifier: String?) async throws {
        try await calendarSync.selectCalendar(identifier: identifier)
        try await synchronizeCalendarIfEnabled()
    }

    func shifts(from start: Date, to end: Date) throws -> [Shift] {
        try shiftRepository.shifts(from: start, to: end)
    }
    
    func isOnBreak() -> Bool {
        trackerService.isOnBreak
    }
    
    // MARK: - Proxies for UI
    
    private var paySettingsProvider: (Date) -> PaySettings? {
        { [settingsVM] in settingsVM.paySettings(for: $0) }
    }

    func currentType(for date: Date) -> ShiftType {
        calculator.currentType(for: date, calendar: SwedishMarket.calendar, paySettingsProvider: paySettingsProvider)
    }

    /// The type shown for a shift. Worked out from the current settings, so it
    /// follows changes to the OB hours.
    func dominantType(for shift: Shift) -> ShiftType {
        Shift.calculateDominantType(
            start: shift.start,
            end: shift.end,
            holidayService: shiftRepository.holidayService
        ) { settingsVM.paySettings(for: $0)?.obWindows ?? .standard }
    }
    
    func earningsForFullShift(_ shift: Shift) -> Decimal {
        return calculator.earningsForFullShift(shift, calendar: SwedishMarket.calendar, paySettingsProvider: paySettingsProvider)
    }
    
    // MARK: - Shift Month Stats
    
    /// Net earnings of `shifts`, counting only hours inside `interval` when given.
    func totalEarningsForShifts(_ shifts: [Shift], within interval: DateInterval? = nil) -> Decimal {
        return shifts.reduce(0) { total, shift in
            total + calculator.breakdown(
                for: shift,
                workedUntil: shift.end,
                within: interval,
                calendar: SwedishMarket.calendar,
                paySettingsProvider: paySettingsProvider
            ).netPay
        }
    }

    /// Net pay a whole month is expected to give: its shifts, and with a
    /// monthly salary whatever is left of the salary.
    func expectedEarnings(for shifts: [Shift], in month: DateInterval) -> Decimal {
        totalEarningsForShifts(shifts, within: month)
            + settingsVM.unscheduledSalary(in: WorkMonth(containing: month.start)).netPay
    }

    /// Paid hours of every shift inside `interval`.
    private func scheduledHours(in interval: DateInterval) -> Double {
        let shifts = (try? shiftRepository.shifts(from: interval.start, to: interval.end)) ?? []
        return shifts.reduce(0) { total, shift in
            calculator.workSegments(for: shift, workedUntil: shift.end).reduce(total) { sum, segment in
                let start = max(segment.start, interval.start)
                let end = min(segment.end, interval.end)
                return start < end ? sum + end.timeIntervalSince(start) / 3600 : sum
            }
        }
    }

    /// Worked hours per OB type, counting only hours inside `interval` when given.
    func workedHoursByType(for shifts: [Shift], within interval: DateInterval? = nil) -> HoursByShiftType {
        var hoursByType = HoursByShiftType()
        for shift in shifts {
            for segment in calculator.workSegments(for: shift, workedUntil: shift.end) {
                var current = interval.map { max(segment.start, $0.start) } ?? segment.start
                let segmentEnd = interval.map { min(segment.end, $0.end) } ?? segment.end
                while current < segmentEnd {
                    let boundary = calculator.nextRateBoundary(after: current, calendar: SwedishMarket.calendar, paySettingsProvider: paySettingsProvider)
                    let segEnd = min(boundary, segmentEnd)
                    let type = calculator.currentType(for: current, calendar: SwedishMarket.calendar, paySettingsProvider: paySettingsProvider)
                    let seconds = segEnd.timeIntervalSince(current)
                    hoursByType.add(hours: seconds / 3600.0, for: type)
                    current = segEnd
                }
            }
        }
        return hoursByType
    }
}

// MARK: - Legacy Migration

struct LegacyShift: Codable, Identifiable {
    var id: UUID
    var start: Date
    var end: Date
    var breakStart: Date?
    var breakEnd: Date?
    var breakPaid: Bool
    var calendarEventId: String?
}
