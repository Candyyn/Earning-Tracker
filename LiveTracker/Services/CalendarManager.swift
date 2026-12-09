import EventKit
import Foundation

enum CalendarManagerError: LocalizedError {
    case accessDenied
    case iCloudSourceUnavailable
    case calendarChoiceNeeded
    case calendarBindingUnavailable
    case eventIdentifierUnavailable
    case eventChangedInICloud

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            String(localized: "Kalenderåtkomst nekades. Aktivera full kalenderåtkomst i Inställningar.")
        case .iCloudSourceUnavailable:
            #if targetEnvironment(simulator)
            String(localized: "Simulatorn saknar både en iCloud-kalender och en skrivbar lokal testkalender.")
            #else
            String(localized: "Ingen skrivbar iCloud-kalender hittades. Aktivera Kalender i iCloud och försök igen.")
            #endif
        case .calendarChoiceNeeded:
            String(localized: "Flera möjliga kalendrar hittades. Välj vilken kalender som ska användas under Inställningar > Kalender.")
        case .calendarBindingUnavailable:
            String(localized: "Den valda kalendern kunde inte hittas. Välj kalender igen under Inställningar > Kalender. Ingen synkning utfördes.")
        case .eventIdentifierUnavailable:
            String(localized: "Kalendern returnerade inget id för det sparade arbetspasset.")
        case .eventChangedInICloud:
            String(localized: "Arbetspasset har ändrats i iCloud sedan det öppnades. Synka och öppna passet igen.")
        }
    }
}

/// EventKit adapter for the calendar that owns LiveTracker's shifts. Which
/// calendar that is lives in `CalendarLocator`; the break details stored in
/// event notes live in `ShiftEventNotes`.
@MainActor
final class CalendarManager: CalendarProviding {
    private let store: EKEventStore
    private let locator: CalendarLocator
    /// Title of every shift event, whichever calendar holds it.
    private let eventTitle = "Arbetspass"
    private var changeHandler: (@MainActor () -> Void)?

    /// Titles used by the old work/break/work representation; matched only
    /// when collapsing legacy events into one.
    private enum LegacyBreakTitle {
        static let paid = "Rast (betald)"
        static let unpaid = "Rast (obetald)"
    }

    init(defaults: UserDefaults = .standard, store: EKEventStore = EKEventStore()) {
        self.store = store
        self.locator = CalendarLocator(store: store, defaults: defaults)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(eventStoreChanged),
            name: .EKEventStoreChanged,
            object: store
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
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
        let granted = try await store.requestFullAccessToEvents()
        guard granted else { throw CalendarManagerError.accessDenied }
        do {
            _ = try locator.shiftsCalendar()
        } catch CalendarManagerError.calendarChoiceNeeded {
            // Connected; the user picks the calendar in the next step.
        }
    }

    func setChangeHandler(_ handler: (@MainActor () -> Void)?) {
        changeHandler = handler
    }

    var calendarChanged: Bool { locator.calendarChanged }

    func acknowledgeCalendarChange() {
        locator.acknowledgeCalendarChange()
    }

    var selectedCalendarTitle: String? { locator.selectedCalendarTitle }

    func availableCalendars() throws -> [CalendarChoice] {
        try locator.availableCalendars()
    }

    func selectCalendar(identifier: String?) throws {
        try locator.selectCalendar(identifier: identifier)
    }

    @objc private func eventStoreChanged() {
        changeHandler?()
    }

    private func shiftsCalendar() throws -> EKCalendar {
        try locator.shiftsCalendar()
    }

    // MARK: - Save

    func save(_ shift: Shift) throws -> CalendarEventLink {
        let calendar = try shiftsCalendar()
        let shiftURL = ShiftDeepLink(shiftID: shift.id, referenceDate: shift.start).url
        let existingEvents = events(for: shift, in: calendar)
        let existingPrimary = existingEvents.first(where: { $0.title == eventTitle })
            ?? existingEvents.first
        if let expectedRevision = shift.calendarRevision,
           let existingPrimary,
           revision(for: existingPrimary) != expectedRevision {
            throw CalendarManagerError.eventChangedInICloud
        }
        let primary = existingPrimary ?? EKEvent(eventStore: store)

        primary.calendar = calendar
        primary.title = eventTitle
        primary.startDate = shift.start
        primary.endDate = shift.end
        primary.isAllDay = false
        primary.url = shiftURL
        primary.notes = ShiftEventNotes.notes(
            preservingUserTextFrom: primary.notes,
            breakStart: shift.breakStart,
            breakEnd: shift.breakEnd,
            breakPaid: shift.breakPaid
        )
        try store.save(primary, span: .thisEvent, commit: false)

        for event in existingEvents where event !== primary {
            try store.remove(event, span: .thisEvent, commit: false)
        }
        try store.commit()

        guard let eventIdentifier = primary.eventIdentifier else {
            throw CalendarManagerError.eventIdentifierUnavailable
        }
        return CalendarEventLink(
            eventIdentifiers: eventIdentifier,
            syncIdentifier: syncIdentifier(for: shift.id),
            revision: revision(for: primary)
        )
    }

    // MARK: - Fetch and legacy migration

    func fetchShifts(from start: Date, to end: Date) throws -> [CalendarShift] {
        let calendar = try shiftsCalendar()
        var events = fetchedEvents(from: start, to: end, calendar: calendar)

        if try normalizeIdentitiesAndLegacyGroups(events, calendar: calendar) {
            try store.commit()
            events = fetchedEvents(from: start, to: end, calendar: calendar)
        }

        let grouped = Dictionary(grouping: events) { event in
            ShiftDeepLink(url: event.url)?.shiftID ?? UUID()
        }

        return grouped.compactMap { id, group in
            guard let event = group.first else { return nil }
            let metadata = ShiftEventNotes.breakMetadata(from: event.notes)
            return CalendarShift(
                id: id,
                start: event.startDate,
                end: event.endDate,
                breakStart: metadata?.breakStart,
                breakEnd: metadata?.breakEnd,
                breakPaid: metadata?.breakPaid ?? false,
                calendarEventID: event.eventIdentifier,
                syncIdentifier: syncIdentifier(for: id),
                revision: revision(for: event)
            )
        }
        .filter { $0.end > start && $0.start < end }
        .sorted { $0.start < $1.start }
    }

    /// Gives every native event a durable LiveTracker identity and safely
    /// collapses the old work/break/work representation into one event.
    private func normalizeIdentitiesAndLegacyGroups(
        _ events: [EKEvent],
        calendar: EKCalendar
    ) throws -> Bool {
        var changed = false
        var identified: [UUID: [EKEvent]] = [:]

        for event in events {
            if let id = ShiftDeepLink(url: event.url)?.shiftID {
                identified[id, default: []].append(event)
            } else {
                let id = UUID()
                event.url = ShiftDeepLink(shiftID: id, referenceDate: event.startDate).url
                event.notes = ShiftEventNotes.notes(
                    preservingUserTextFrom: event.notes,
                    breakStart: nil,
                    breakEnd: nil,
                    breakPaid: false
                )
                try store.save(event, span: .thisEvent, commit: false)
                changed = true
            }
        }

        for (id, group) in identified where group.count > 1 {
            let sorted = group.sorted { $0.startDate < $1.startDate }
            guard let primary = sorted.first else { continue }
            let breakEvent = sorted.first {
                $0.title == LegacyBreakTitle.paid || $0.title == LegacyBreakTitle.unpaid
            }

            primary.calendar = calendar
            primary.title = eventTitle
            primary.startDate = sorted.map(\.startDate).min() ?? primary.startDate
            primary.endDate = sorted.map(\.endDate).max() ?? primary.endDate
            primary.url = ShiftDeepLink(shiftID: id, referenceDate: primary.startDate).url
            primary.notes = ShiftEventNotes.notes(
                preservingUserTextFrom: primary.notes,
                breakStart: breakEvent?.startDate,
                breakEnd: breakEvent?.endDate,
                breakPaid: breakEvent?.title == LegacyBreakTitle.paid
            )
            try store.save(primary, span: .thisEvent, commit: false)
            for event in sorted.dropFirst() {
                try store.remove(event, span: .thisEvent, commit: false)
            }
            changed = true
        }
        return changed
    }

    private func fetchedEvents(from start: Date, to end: Date, calendar: EKCalendar) -> [EKEvent] {
        let paddedStart = SwedishMarket.calendar.date(byAdding: .day, value: -1, to: start) ?? start
        let paddedEnd = SwedishMarket.calendar.date(byAdding: .day, value: 1, to: end) ?? end
        let predicate = store.predicateForEvents(
            withStart: paddedStart,
            end: paddedEnd,
            calendars: [calendar]
        )
        return store.events(matching: predicate)
    }

    // MARK: - Delete

    func delete(_ shift: Shift) throws {
        let calendar = try shiftsCalendar()
        for event in events(for: shift, in: calendar) {
            try store.remove(event, span: .thisEvent, commit: false)
        }
        try store.commit()
    }

    private func events(for shift: Shift, in calendar: EKCalendar) -> [EKEvent] {
        var result: [EKEvent] = []
        var identifiers = Set<String>()

        for id in CalendarEventLink.eventIdentifiers(in: shift.calendarEventId) {
            guard let event = store.event(withIdentifier: id),
                  event.calendar.calendarIdentifier == calendar.calendarIdentifier else {
                continue
            }
            result.append(event)
            if let identifier = event.eventIdentifier {
                identifiers.insert(identifier)
            }
        }

        // EventKit identifiers may change after an account refresh. Search the
        // same broad horizon as reconciliation before deciding to create a new
        // event, which avoids duplicates when an identifier was replaced.
        let start = SwedishMarket.calendar.date(byAdding: .month, value: -CalendarSyncHorizon.monthsBack, to: shift.start) ?? shift.start
        let end = SwedishMarket.calendar.date(byAdding: .month, value: CalendarSyncHorizon.monthsForward, to: shift.end) ?? shift.end
        for event in fetchedEvents(from: start, to: end, calendar: calendar) {
            guard ShiftDeepLink(url: event.url)?.shiftID == shift.id else { continue }
            if let identifier = event.eventIdentifier, identifiers.contains(identifier) {
                continue
            }
            result.append(event)
        }
        return result
    }

    // MARK: - Metadata and identity

    private func syncIdentifier(for id: UUID) -> String {
        "livetracker:\(id.uuidString.lowercased())"
    }

    private func revision(for event: EKEvent) -> String {
        [
            event.calendarItemExternalIdentifier ?? "",
            String(event.lastModifiedDate?.timeIntervalSinceReferenceDate ?? 0),
            String(event.startDate.timeIntervalSinceReferenceDate),
            String(event.endDate.timeIntervalSinceReferenceDate)
        ].joined(separator: ":")
    }
}
