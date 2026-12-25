import EventKit
import Foundation

nonisolated enum CalendarManagerError: LocalizedError {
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

/// Reads and writes shift events. An actor of its own, because EventKit searches
/// are synchronous and cover several years, which would stall the interface.
/// Events never leave it; callers get `Sendable` copies. Which calendar holds
/// the shifts lives in `CalendarLocator`; the details stored in event notes
/// live in `ShiftEventNotes`.
actor CalendarEventStore {
    private let store: EKEventStore
    private let locator: CalendarLocator
    /// Title of every shift event, whichever calendar holds it.
    private let eventTitle = "Arbetspass"

    /// Titles used by the old work/break/work representation; matched only
    /// when collapsing legacy events into one.
    private enum LegacyBreakTitle {
        static let paid = "Rast (betald)"
        static let unpaid = "Rast (obetald)"

        static func matches(_ event: EKEvent) -> Bool {
            event.title == paid || event.title == unpaid
        }
    }

    init(bindings: CalendarBindingStore, store: sending EKEventStore) {
        self.store = store
        self.locator = CalendarLocator(store: store, bindings: bindings)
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

    func availableCalendars() throws -> [CalendarChoice] {
        try locator.availableCalendars()
    }

    func selectCalendar(identifier: String?) throws {
        try locator.selectCalendar(identifier: identifier)
    }

    /// Runs changes that end in a commit. Uncommitted changes are dropped on
    /// failure; otherwise the next successful commit would include them.
    private func transaction<T>(_ changes: () throws -> T) throws -> T {
        do {
            return try changes()
        } catch {
            store.reset()
            throw error
        }
    }

    // MARK: - Save

    func save(_ shift: ShiftEventDraft) throws -> CalendarEventLink {
        let calendar = try locator.shiftsCalendar()
        let existingEvents = events(for: shift, in: calendar)
        let existingPrimary = existingEvents.first(where: { $0.title == eventTitle })
            ?? existingEvents.first
        if let expectedRevision = shift.calendarRevision,
           let existingPrimary,
           revision(for: existingPrimary) != expectedRevision {
            throw CalendarManagerError.eventChangedInICloud
        }
        let primary = existingPrimary ?? EKEvent(eventStore: store)
        let redundant = redundantEvents(in: existingEvents, besides: primary)

        try transaction {
            primary.calendar = calendar
            primary.title = eventTitle
            primary.startDate = shift.start
            primary.endDate = shift.end
            primary.isAllDay = false
            identify(
                primary, as: shift.id,
                breakStart: shift.breakStart, breakEnd: shift.breakEnd, breakPaid: shift.breakPaid
            )
            try store.save(primary, span: .thisEvent, commit: false)
            for event in redundant {
                try store.remove(event, span: .thisEvent, commit: false)
            }
            try store.commit()
        }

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
        let calendar = try locator.shiftsCalendar()
        var events = shiftEvents(from: start, to: end, calendar: calendar)

        let normalized = try transaction {
            let changed = try normalizeIdentities(events, calendar: calendar)
            if changed { try store.commit() }
            return changed
        }
        if normalized {
            events = shiftEvents(from: start, to: end, calendar: calendar)
        }

        let grouped = Dictionary(grouping: events) { event in
            link(of: event)?.shiftID ?? UUID()
        }

        return grouped.compactMap { id, group in
            guard let event = group.first else { return nil }
            let metadata = alignedBreakMetadata(for: event)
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

    /// Gives every native event a durable LiveTracker identity of its own, and
    /// collapses the old work/break/work representation into one event.
    private func normalizeIdentities(
        _ events: [EKEvent],
        calendar: EKCalendar
    ) throws -> Bool {
        var changed = false
        var identified: [UUID: [EKEvent]] = [:]

        for event in events {
            if let id = link(of: event)?.shiftID {
                identified[id, default: []].append(event)
            } else {
                identify(event, as: UUID())
                try store.save(event, span: .thisEvent, commit: false)
                changed = true
            }
        }

        for (id, group) in identified where group.count > 1 {
            let sorted = group.sorted { $0.startDate < $1.startDate }
            guard let primary = sorted.first else { continue }
            guard let breakEvent = sorted.first(where: LegacyBreakTitle.matches) else {
                try separateCopies(sorted)
                changed = true
                continue
            }

            primary.calendar = calendar
            primary.title = eventTitle
            primary.startDate = sorted.map(\.startDate).min() ?? primary.startDate
            primary.endDate = sorted.map(\.endDate).max() ?? primary.endDate
            identify(
                primary, as: id,
                breakStart: breakEvent.startDate, breakEnd: breakEvent.endDate,
                breakPaid: breakEvent.title == LegacyBreakTitle.paid
            )
            try store.save(primary, span: .thisEvent, commit: false)
            for event in sorted.dropFirst() {
                try store.remove(event, span: .thisEvent, commit: false)
            }
            changed = true
        }
        return changed
    }

    /// Copying or repeating an event in a calendar app copies its link too. The
    /// event at the linked time keeps the identity and the others become
    /// shifts of their own; exact duplicates are removed.
    private func separateCopies(_ events: [EKEvent]) throws {
        guard let original = events.first(where: {
            guard let linkedStart = link(of: $0)?.referenceDate else { return false }
            return abs(linkedStart.timeIntervalSince($0.startDate)) < 1
        }) ?? events.first else { return }
        let duplicates = redundantEvents(in: events, besides: original)

        for event in events where event !== original {
            if duplicates.contains(where: { $0 === event }) {
                try store.remove(event, span: .thisEvent, commit: false)
                continue
            }
            let metadata = alignedBreakMetadata(for: event)
            identify(
                event, as: UUID(),
                breakStart: metadata?.breakStart, breakEnd: metadata?.breakEnd,
                breakPaid: metadata?.breakPaid ?? false
            )
            try store.save(event, span: .thisEvent, commit: false)
        }
    }

    /// Events that describe the same shift as `primary`: the pieces of a legacy
    /// group, or duplicates at the same time. Copies at other times are not.
    private func redundantEvents(in events: [EKEvent], besides primary: EKEvent) -> [EKEvent] {
        let isLegacyGroup = events.contains(where: LegacyBreakTitle.matches)
        return events.filter {
            $0 !== primary && (
                isLegacyGroup
                    || ($0.startDate == primary.startDate && $0.endDate == primary.endDate)
            )
        }
    }

    private func alignedBreakMetadata(for event: EKEvent) -> ShiftEventNotes.BreakMetadata? {
        ShiftEventNotes.breakMetadata(from: event.notes)?.aligned(
            toShiftFrom: event.startDate,
            to: event.endDate,
            originalStart: link(of: event)?.referenceDate
        )
    }

    /// Events that count as shifts. All-day events (holidays, birthdays, notes)
    /// have no working hours, so they are left alone.
    private func shiftEvents(from start: Date, to end: Date, calendar: EKCalendar) -> [EKEvent] {
        fetchedEvents(from: start, to: end, calendar: calendar)
            .filter { !$0.isAllDay && $0.startDate < $0.endDate }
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

    func delete(_ shift: ShiftEventDraft) throws {
        let calendar = try locator.shiftsCalendar()
        let events = events(for: shift, in: calendar)
        guard let primary = events.first else { return }
        try transaction {
            for event in [primary] + redundantEvents(in: events, besides: primary) {
                try store.remove(event, span: .thisEvent, commit: false)
            }
            try store.commit()
        }
    }

    private func events(for shift: ShiftEventDraft, in calendar: EKCalendar) -> [EKEvent] {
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
            guard link(of: event)?.shiftID == shift.id else { continue }
            if let identifier = event.eventIdentifier, identifiers.contains(identifier) {
                continue
            }
            result.append(event)
        }
        return result
    }

    // MARK: - Metadata and identity

    /// The link that identifies the event's shift, wherever it is stored.
    private func link(of event: EKEvent) -> ShiftDeepLink? {
        ShiftDeepLink(url: event.url) ?? ShiftEventNotes.link(from: event.notes)
    }

    /// Marks `event` as the shift with `id`. The link goes in the URL field, so
    /// it can be tapped in Calendar, unless the user keeps a link of their own
    /// there, such as a meeting. That one stays and ours goes in the notes.
    private func identify(
        _ event: EKEvent,
        as id: UUID,
        breakStart: Date? = nil,
        breakEnd: Date? = nil,
        breakPaid: Bool = false
    ) {
        let link = ShiftDeepLink(shiftID: id, referenceDate: event.startDate)
        let hasOtherURL = event.url != nil && ShiftDeepLink(url: event.url) == nil
        if !hasOtherURL {
            event.url = link.url
        }
        event.notes = ShiftEventNotes.notes(
            preservingUserTextFrom: event.notes,
            breakStart: breakStart,
            breakEnd: breakEnd,
            breakPaid: breakPaid,
            link: hasOtherURL ? link : nil
        )
    }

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
