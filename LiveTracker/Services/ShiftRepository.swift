import Foundation
import Observation
import SwiftData

@Observable
@MainActor
final class ShiftRepository {
    private(set) var currentMonthShifts: [Shift] = []
    private(set) var currentMonthStart: Date?
    private(set) var currentMonthInterval: DateInterval?
    /// Goes up whenever shifts may have changed.
    private(set) var revision: UInt64 = 0
    
    let modelContext: ModelContext
    let holidayService: HolidayProviding
    let calendarService: CalendarProviding
    @ObservationIgnored private let writeChanges: (ModelContext) throws -> Void
    
    /// `writeChanges` is replaced in tests, to see what a failed save leaves.
    init(
        modelContext: ModelContext,
        holidayService: HolidayProviding,
        calendarService: CalendarProviding,
        writeChanges: @escaping (ModelContext) throws -> Void = { try $0.save() }
    ) {
        self.modelContext = modelContext
        self.writeChanges = writeChanges
        self.holidayService = holidayService
        self.calendarService = calendarService
    }
    
    /// Saves, or undoes every pending change. Left in the context, they would
    /// show in the app and be saved later although the user was told otherwise.
    private func commit() throws {
        do {
            try writeChanges(modelContext)
        } catch {
            let edited = modelContext.changedModelsArray
                .compactMap { $0 as? Shift }
                .map(\.persistentModelID)
            modelContext.rollback()
            // The objects show the undone values until they are fetched again.
            _ = try? modelContext.fetch(FetchDescriptor<Shift>(
                predicate: #Predicate { edited.contains($0.persistentModelID) }
            ))
            throw error
        }
    }

    func refreshShifts(referenceDate: Date = .now, calendar: Calendar = SwedishMarket.calendar) throws {
        guard let start = calendar.date(
            from: calendar.dateComponents([.year, .month], from: referenceDate)
        ), let end = calendar.date(byAdding: .month, value: 1, to: start) else {
            throw CocoaError(.coderInvalidValue)
        }
        
        // Overlap, not start date: a night shift from the last day of the
        // previous month still earns money in this one after midnight.
        let descriptor = FetchDescriptor<Shift>(
            predicate: #Predicate { shift in
                shift.end > start && shift.start < end
            }
        )

        currentMonthShifts = try modelContext.fetch(descriptor)
        currentMonthStart = start
        currentMonthInterval = DateInterval(start: start, end: end)
        revision &+= 1
        var updatedDominantType = false
        for shift in currentMonthShifts where shift.dominantShiftType == nil {
            shift.updateDominantType(holidayService: holidayService)
            updatedDominantType = true
        }
        if updatedDominantType {
            try commit()
        }
    }

    @discardableResult
    func refreshShiftsIfMonthChanged(
        referenceDate: Date,
        calendar: Calendar
    ) throws -> Bool {
        guard let monthStart = calendar.date(
            from: calendar.dateComponents([.year, .month], from: referenceDate)
        ) else {
            throw CocoaError(.coderInvalidValue)
        }
        guard currentMonthStart != monthStart else { return false }

        try refreshShifts(referenceDate: referenceDate, calendar: calendar)
        return true
    }
    
    func delete(_ shift: Shift) throws {
        try delete([shift])
    }

    func delete(_ shifts: [Shift]) throws {
        for shift in shifts {
            modelContext.delete(shift)
        }
        try commit()
        try refreshShifts()
    }
    
    func insert(_ shift: Shift) throws {
        try insert([shift])
    }

    func insert(_ shifts: [Shift]) throws {
        for shift in shifts {
            modelContext.insert(shift)
        }
        try commit()
        try refreshShifts()
    }
    
    func save() throws {
        try commit()
        try refreshShifts()
    }

    func shift(withID id: UUID) throws -> Shift? {
        var descriptor = FetchDescriptor<Shift>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    func firstShift() throws -> Shift? {
        var descriptor = FetchDescriptor<Shift>(sortBy: [SortDescriptor(\Shift.start)])
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    func latestShift() throws -> Shift? {
        var descriptor = FetchDescriptor<Shift>(sortBy: [SortDescriptor(\Shift.start, order: .reverse)])
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    func shifts(from start: Date, to end: Date) throws -> [Shift] {
        let descriptor = FetchDescriptor<Shift>(
            predicate: #Predicate { shift in
                shift.end > start && shift.start < end
            },
            sortBy: [SortDescriptor(\Shift.start)]
        )
        return try modelContext.fetch(descriptor)
    }
    
    func importCalendarShifts(referenceDate: Date = .now, calendar: Calendar = SwedishMarket.calendar) async throws {
        let interval = try calendarSyncInterval(referenceDate: referenceDate, calendar: calendar)
        if calendarService.calendarChanged {
            try detachShiftsFromPreviousCalendar()
            calendarService.acknowledgeCalendarChange()
        }
        let calendarShifts = try await calendarService.fetchShifts(
            from: interval.start,
            to: interval.end
        )
        let syncRecords = calendarShifts.map { shift in
            ShiftSyncRecord(
                calendarShift: shift,
                dominantShiftType: Shift.calculateDominantType(
                    start: shift.start,
                    end: shift.end,
                    holidayService: holidayService
                )
            )
        }

        let container = modelContext.container
        let syncActor = ShiftSyncActor(modelContainer: container)
        try await syncActor.syncCalendarShifts(
            syncRecords,
            from: interval.start,
            to: interval.end
        )
        try refreshShifts(referenceDate: referenceDate, calendar: calendar)
    }

    /// Turns every calendar-linked shift back into a local draft so the next
    /// export uploads it to the newly created calendar. Without this, the
    /// empty new calendar would look like every shift had been deleted.
    private func detachShiftsFromPreviousCalendar() throws {
        let descriptor = FetchDescriptor<Shift>(
            predicate: #Predicate { shift in
                shift.calendarEventId != nil || shift.calendarSyncIdentifier != nil
            }
        )
        for shift in try modelContext.fetch(descriptor) {
            shift.calendarEventId = nil
            shift.calendarSyncIdentifier = nil
            shift.calendarRevision = nil
            shift.calendarMissingSince = nil
        }
        try commit()
    }

    func exportUnsyncedCalendarShifts(
        referenceDate: Date = .now,
        calendar: Calendar = SwedishMarket.calendar
    ) async throws -> Int {
        let interval = try calendarSyncInterval(referenceDate: referenceDate, calendar: calendar)
        let start = interval.start
        let end = interval.end
        let descriptor = FetchDescriptor<Shift>(
            predicate: #Predicate { shift in
                shift.end > start && shift.start < end && shift.calendarEventId == nil
            },
            sortBy: [SortDescriptor(\Shift.start)]
        )

        let shifts = try modelContext.fetch(descriptor)
        for shift in shifts {
            shift.setCalendarLink(try await calendarService.save(ShiftEventDraft(shift)))
            try commit()
        }
        return shifts.count
    }

    private func calendarSyncInterval(
        referenceDate: Date,
        calendar: Calendar
    ) throws -> DateInterval {
        guard let monthStart = calendar.date(
            from: calendar.dateComponents([.year, .month], from: referenceDate)
        ),
              let start = calendar.date(byAdding: .month, value: -CalendarSyncHorizon.monthsBack, to: monthStart),
              let end = calendar.date(byAdding: .month, value: CalendarSyncHorizon.monthsForward, to: monthStart) else {
            throw CocoaError(.coderInvalidValue)
        }
        return DateInterval(start: start, end: end)
    }
}
