import EventKit
import Foundation

/// The app's side of the calendar: what the interface can ask for right away,
/// and the way into `CalendarEventStore` for everything that takes time.
@MainActor
final class CalendarManager: CalendarProviding {
    private let bindings: CalendarBindingStore
    private let events: CalendarEventStore
    private var changeHandler: (@MainActor () -> Void)?
    private var changeObservation: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, store: sending EKEventStore = EKEventStore()) {
        bindings = CalendarBindingStore(defaults: defaults)
        events = CalendarEventStore(bindings: bindings, store: store)
        // Posted on whichever thread EventKit is used from; this brings it here.
        changeObservation = Task { [weak self] in
            let changes = NotificationCenter.default
                .notifications(named: .EKEventStoreChanged)
                .map { _ in }
            for await _ in changes {
                self?.changeHandler?()
            }
        }
    }

    deinit {
        changeObservation?.cancel()
    }

    var authorizationStatus: CalendarAccessStatus {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined:
            .notDetermined
        case .fullAccess:
            .fullAccess
        case .denied, .restricted, .writeOnly:
            .denied
        @unknown default:
            .unavailable
        }
    }

    func requestAccess() async throws {
        try await events.requestAccess()
    }

    func setChangeHandler(_ handler: (@MainActor () -> Void)?) {
        changeHandler = handler
    }

    var calendarChanged: Bool { bindings.calendarChanged }

    func acknowledgeCalendarChange() {
        bindings.setCalendarChanged(false)
    }

    var selectedCalendarTitle: String? { bindings.selectedCalendarTitle }

    var selectedCalendarIdentifier: String? { bindings.load()?.calendarIdentifier }

    func availableCalendars() async throws -> [CalendarChoice] {
        try await events.availableCalendars()
    }

    func selectCalendar(identifier: String?) async throws {
        try await events.selectCalendar(identifier: identifier)
    }

    func save(_ shift: ShiftEventDraft) async throws -> CalendarEventLink {
        try await events.save(shift)
    }

    func fetchShifts(from start: Date, to end: Date) async throws -> [CalendarShift] {
        try await events.fetchShifts(from: start, to: end)
    }

    func delete(_ shift: ShiftEventDraft) async throws {
        try await events.delete(shift)
    }
}
