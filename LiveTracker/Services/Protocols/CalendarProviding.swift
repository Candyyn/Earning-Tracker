import Foundation

nonisolated enum CalendarAccessStatus: Equatable {
    case notDetermined
    case denied
    case fullAccess
    case unavailable
}

nonisolated struct CalendarShift: Sendable {
    let id: UUID
    let start: Date
    let end: Date
    let breakStart: Date?
    let breakEnd: Date?
    let breakPaid: Bool
    let calendarEventID: String?
    let syncIdentifier: String
    let revision: String
}

/// What a calendar event needs to know about a shift. A copy, so it can be sent
/// to `CalendarEventStore`; the database object itself cannot leave its context.
nonisolated struct ShiftEventDraft: Sendable {
    let id: UUID
    let start: Date
    let end: Date
    let breakStart: Date?
    let breakEnd: Date?
    let breakPaid: Bool
    let calendarEventId: String?
    let calendarRevision: String?
}

extension ShiftEventDraft {
    init(_ shift: Shift) {
        self.init(
            id: shift.id,
            start: shift.start,
            end: shift.end,
            breakStart: shift.breakStart,
            breakEnd: shift.breakEnd,
            breakPaid: shift.breakPaid,
            calendarEventId: shift.calendarEventId,
            calendarRevision: shift.calendarRevision
        )
    }
}

nonisolated struct CalendarEventLink: Equatable, Sendable {
    let eventIdentifiers: String
    let syncIdentifier: String
    let revision: String

    /// Splits a stored `;`-joined event identifier list.
    static func eventIdentifiers(in value: String?) -> [String] {
        value?.split(separator: ";").map(String.init) ?? []
    }
}

/// Months around the reference month that calendar sync reconciles. Event
/// lookup by URL must search the same window to avoid creating duplicates.
nonisolated enum CalendarSyncHorizon {
    static let monthsBack = 18
    static let monthsForward = 19
}

@MainActor
protocol CalendarProviding {
    var authorizationStatus: CalendarAccessStatus { get }
    func requestAccess() async throws
    func setChangeHandler(_ handler: (@MainActor () -> Void)?)
    /// True after the shifts calendar was created or switched. Event links
    /// stored on local shifts then point at another calendar, so they must be
    /// re-uploaded rather than treated as deleted in iCloud.
    var calendarChanged: Bool { get }
    func acknowledgeCalendarChange()
    /// Title of the calendar shifts sync with, or nil before one is chosen.
    var selectedCalendarTitle: String? { get }
    /// Identifies that calendar; titles are not unique.
    var selectedCalendarIdentifier: String? { get }
    func availableCalendars() async throws -> [CalendarChoice]
    /// Switches to the calendar with `identifier`, or creates a new
    /// "Arbetspass" calendar when it is nil.
    func selectCalendar(identifier: String?) async throws
    func save(_ shift: ShiftEventDraft) async throws -> CalendarEventLink
    func fetchShifts(from start: Date, to end: Date) async throws -> [CalendarShift]
    func delete(_ shift: ShiftEventDraft) async throws
}
