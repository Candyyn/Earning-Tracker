//
//  Shift.swift
//  Tracker
//
//  Created by Emil Magnusson on 2025-08-11.
//

import Foundation
import SwiftData

@Model
final class Shift: Identifiable {
    var id: UUID
    var start: Date
    var end: Date
    var breakStart: Date?
    var breakEnd: Date?
    var breakPaid: Bool
    
    var calendarEventId: String?
    var calendarSyncIdentifier: String?
    var calendarRevision: String?
    var calendarMissingSince: Date?
    /// The type with the standard OB hours. Views use
    /// `EarningsViewModel.dominantType(for:)`, which follows the settings.
    var dominantShiftType: ShiftType?
    
    init(
        id: UUID = UUID(),
        start: Date,
        end: Date,
        breakStart: Date? = nil,
        breakEnd: Date? = nil,
        breakPaid: Bool = false,
        calendarEventId: String? = nil,
        calendarSyncIdentifier: String? = nil,
        calendarRevision: String? = nil
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.breakStart = breakStart
        self.breakEnd = breakEnd
        self.breakPaid = breakPaid
        self.calendarEventId = calendarEventId
        self.calendarSyncIdentifier = calendarSyncIdentifier
        self.calendarRevision = calendarRevision
        self.calendarMissingSince = nil
        self.dominantShiftType = nil
    }
    
    func setCalendarLink(_ link: CalendarEventLink) {
        calendarEventId = link.eventIdentifiers
        calendarSyncIdentifier = link.syncIdentifier
        calendarRevision = link.revision
        calendarMissingSince = nil
    }

    @MainActor
    func updateDominantType(holidayService: HolidayProviding) {
        dominantShiftType = Self.calculateDominantType(
            start: start,
            end: end,
            holidayService: holidayService
        )
    }

    @MainActor
    static func calculateDominantType(
        start: Date,
        end: Date,
        holidayService: HolidayProviding,
        obWindows: (Date) -> OBWindows = { _ in .standard }
    ) -> ShiftType {
        guard start < end else { return .day }

        let calendar = SwedishMarket.calendar
        let startYear = calendar.component(.year, from: start)
        let endYear = calendar.component(.year, from: end)
        let holidays = ((startYear - 1)...(endYear + 1)).map {
            holidayService.cachedHolidays(for: $0, calendar: calendar)
        }
        let holidayBoundaries = holidays.flatMap(\.allBoundaries)
        var counts: [ShiftType: TimeInterval] = [:]

        var current = start
        while current < end {
            let windows = obWindows(current)
            let next = min(end, windows.nextBoundary(
                after: current,
                calendar: calendar,
                holidayBoundaries: holidayBoundaries
            ))
            let type = windows.shiftType(for: current, calendar: calendar, holidays: holidays)
            counts[type, default: 0] += next.timeIntervalSince(current)
            current = next
        }

        if counts[.holidayMajor, default: 0] > 0 { return .holidayMajor }
        if counts[.holiday, default: 0] > 0 { return .holiday }

        let weekendOnly = counts[.weekend, default: 0] > 0
            && counts[.day, default: 0] + counts[.evening, default: 0] + counts[.night, default: 0] == 0
        if weekendOnly { return .weekend }

        // The first type wins a tie, so the label never varies between launches.
        let longest = counts.values.max() ?? 0
        return ShiftType.allCases.first { counts[$0, default: 0] == longest } ?? .day
    }
}
