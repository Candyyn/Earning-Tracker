import Foundation

enum CalendarAccessStatus: Equatable {
    case notDetermined
    case denied
    case fullAccess
    case unavailable
}

struct CalendarShift: Sendable {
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

struct CalendarEventLink: Equatable, Sendable {
    let eventIdentifiers: String
    let syncIdentifier: String
    let revision: String

    /// Splits a stored `;`-joined event identifier list.
    nonisolated static func eventIdentifiers(in value: String?) -> [String] {
        value?.split(separator: ";").map(String.init) ?? []
    }
}

/// Months around the reference month that calendar sync reconciles. Event
/// lookup by URL must search the same window to avoid creating duplicates.
enum CalendarSyncHorizon {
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
    func availableCalendars() throws -> [CalendarChoice]
    /// Switches to the calendar with `identifier`, or creates a new
    /// "Arbetspass" calendar when it is nil.
    func selectCalendar(identifier: String?) throws
    func save(_ shift: Shift) throws -> CalendarEventLink
    func fetchShifts(from start: Date, to end: Date) throws -> [CalendarShift]
    func delete(_ shift: Shift) throws
}
