import Foundation
@testable import LiveTracker

@MainActor
final class MockCalendarService: CalendarProviding {
    var authorizationStatus: CalendarAccessStatus
    var requestError: Error?
    var saveError: Error?
    /// Saves that succeed before `saveError` is thrown.
    var savesBeforeError = 0
    var fetchedShifts: [CalendarShift] = []
    /// How long a save takes, for tests of what may happen meanwhile.
    var saveDuration: Duration?
    private(set) var saveCallCount = 0
    private(set) var deleteCallCount = 0
    private(set) var operationLog: [String] = []

    init(authorizationStatus: CalendarAccessStatus = .notDetermined) {
        self.authorizationStatus = authorizationStatus
    }

    func requestAccess() async throws {
        if let requestError { throw requestError }
        authorizationStatus = .fullAccess
    }

    func setChangeHandler(_ handler: (@MainActor () -> Void)?) {}

    var calendarChanged = false
    var calendars: [CalendarChoice] = [CalendarChoice(id: "mock-calendar", title: "Arbetspass", accountTitle: "iCloud")]
    var selectedCalendarTitle: String? = "Arbetspass"
    var selectedCalendarIdentifier: String? = "mock-calendar"

    func acknowledgeCalendarChange() {
        calendarChanged = false
    }

    func availableCalendars() throws -> [CalendarChoice] { calendars }

    func selectCalendar(identifier: String?) throws {
        let title = calendars.first { $0.id == identifier }?.title ?? "Arbetspass"
        let id = identifier ?? "mock-created-calendar"
        if id != selectedCalendarIdentifier {
            calendarChanged = true
        }
        selectedCalendarIdentifier = id
        selectedCalendarTitle = title
    }

    func save(_ shift: ShiftEventDraft) async throws -> CalendarEventLink {
        saveCallCount += 1
        operationLog.append("save")
        if let saveDuration { try await Task.sleep(for: saveDuration) }
        if let saveError, saveCallCount > savesBeforeError { throw saveError }
        return CalendarEventLink(
            eventIdentifiers: "mock-event-\(shift.id.uuidString)",
            syncIdentifier: "livetracker:\(shift.id.uuidString.lowercased())",
            revision: "mock-revision-\(saveCallCount)"
        )
    }

    func fetchShifts(from start: Date, to end: Date) throws -> [CalendarShift] {
        operationLog.append("fetch")
        return fetchedShifts
    }

    func delete(_ shift: ShiftEventDraft) throws {
        deleteCallCount += 1
        operationLog.append("delete")
    }
}
