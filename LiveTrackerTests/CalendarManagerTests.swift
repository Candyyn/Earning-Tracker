import EventKit
import Foundation
import Testing
@testable import LiveTracker

private nonisolated func hasSimulatorCalendarAccess() -> Bool {
    #if targetEnvironment(simulator)
    EKEventStore.authorizationStatus(for: .event) == .fullAccess
        || ProcessInfo.processInfo.environment["REQUIRE_CALENDAR_ACCESS"] != nil
    #else
    false
    #endif
}

/// Runs against the simulator's own calendar database, so it needs access:
/// `xcrun simctl privacy <device> grant calendar studio.magnusson.LiveTrack`.
/// Skipped where that has not been granted, and never run on a real device. CI
/// sets `REQUIRE_CALENDAR_ACCESS`, so there a missing grant fails instead.
@MainActor
@Suite(.serialized, .enabled(if: hasSimulatorCalendarAccess()))
struct CalendarManagerTests {
    private let calendar = SwedishMarket.calendar

    @Test func aCopiedEventBecomesAShiftOfItsOwn() async throws {
        try await withManager { manager, store, eventCalendar in
            let shift = try makeShift()
            _ = try await manager.save(ShiftEventDraft(shift))
            try copyEvent(of: shift, daysLater: 1, store: store, calendar: eventCalendar)

            let shifts = try await fetch(manager)

            #expect(shifts.count == 2)
            #expect(shifts.first?.id == shift.id)
            #expect(shifts.first?.start == shift.start)
            #expect(shifts.first?.end == shift.end)
            let copy = try #require(shifts.last)
            #expect(copy.id != shift.id)
            #expect(copy.start == shift.start.addingTimeInterval(24 * 3600))
            #expect(copy.breakStart == shift.breakStart?.addingTimeInterval(24 * 3600))
            // The identities are now settled.
            #expect(try await fetch(manager).map(\.id) == shifts.map(\.id))
        }
    }

    @Test func deletingAShiftKeepsACopyOfItsEvent() async throws {
        try await withManager { manager, store, eventCalendar in
            let shift = try makeShift()
            _ = try await manager.save(ShiftEventDraft(shift))
            try copyEvent(of: shift, daysLater: 1, store: store, calendar: eventCalendar)
            shift.calendarEventId = try #require(
                events(store, eventCalendar).first { $0.startDate == shift.start }?.eventIdentifier
            )

            try await manager.delete(ShiftEventDraft(shift))

            #expect(try await fetch(manager).map(\.start) == [shift.start.addingTimeInterval(24 * 3600)])
        }
    }

    @Test func allDayEventsAreNotShifts() async throws {
        try await withManager { manager, store, eventCalendar in
            let event = EKEvent(eventStore: store)
            event.calendar = eventCalendar
            event.title = "Semester"
            event.startDate = try date(15, 0)
            event.endDate = try date(15, 0)
            event.isAllDay = true
            try store.save(event, span: .thisEvent, commit: true)

            #expect(try await fetch(manager).isEmpty)
            #expect(try events(store, eventCalendar).first?.url == nil)
        }
    }

    @Test func legacyWorkBreakWorkEventsStillCollapseIntoOneShift() async throws {
        try await withManager { manager, store, eventCalendar in
            let id = UUID()
            for (title, from, to) in [("Arbetspass", 8, 12), ("Rast (obetald)", 12, 13), ("Arbetspass", 13, 17)] {
                let event = EKEvent(eventStore: store)
                event.calendar = eventCalendar
                event.title = title
                event.startDate = try date(15, from)
                event.endDate = try date(15, to)
                event.url = ShiftDeepLink(shiftID: id, referenceDate: try date(15, 8)).url
                try store.save(event, span: .thisEvent, commit: true)
            }

            let shifts = try await fetch(manager)

            #expect(shifts.count == 1)
            #expect(shifts.first?.id == id)
            #expect(shifts.first?.start == (try date(15, 8)))
            #expect(shifts.first?.end == (try date(15, 17)))
            #expect(shifts.first?.breakStart == (try date(15, 12)))
        }
    }

    /// A calendar can hold events the user made, with a link to a meeting.
    @Test func aLinkTheUserAddedIsKept() async throws {
        try await withManager { manager, store, eventCalendar in
            let meeting = try #require(URL(string: "https://example.com/meeting/123"))
            let event = EKEvent(eventStore: store)
            event.calendar = eventCalendar
            event.title = "Kvällspass"
            event.startDate = try date(15, 16)
            event.endDate = try date(15, 23)
            event.url = meeting
            event.notes = "Ta med nycklar"
            try store.save(event, span: .thisEvent, commit: true)

            let imported = try #require(try await fetch(manager).first)
            #expect(try events(store, eventCalendar).map(\.url) == [meeting])
            // The identity settled, although it is not in the link.
            #expect(try await fetch(manager).map(\.id) == [imported.id])

            // Editing in the app finds the same event and leaves the link too.
            let edited = ShiftEventDraft(
                id: imported.id, start: imported.start, end: try date(15, 22),
                breakStart: try date(15, 18), breakEnd: try date(15, 19), breakPaid: true,
                calendarEventId: nil, calendarRevision: nil
            )
            _ = try await manager.save(edited)
            let saved = try events(store, eventCalendar)
            #expect(saved.map(\.url) == [meeting])
            #expect(saved.first?.notes?.hasPrefix("Ta med nycklar") == true)
            let reread = try #require(try await fetch(manager).first)
            #expect(reread.id == imported.id)
            #expect(reread.end == edited.end)
            #expect(reread.breakStart == edited.breakStart)

            try await manager.delete(edited)
            #expect(try events(store, eventCalendar).isEmpty)
        }
    }

    // MARK: - Helpers

    /// Gives `body` a manager bound to a calendar of its own, removed afterwards.
    private func withManager(_ body: (CalendarManager, EKEventStore, EKCalendar) async throws -> Void) async throws {
        let suite = "CalendarManagerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Shared with the manager to look at the same events; the tests take turns.
        nonisolated(unsafe) let store = EKEventStore()
        let manager = CalendarManager(defaults: defaults, store: store)
        try await manager.selectCalendar(identifier: nil)
        let id = try #require(manager.selectedCalendarIdentifier)
        nonisolated(unsafe) let eventCalendar = try #require(store.calendar(withIdentifier: id))
        defer { try? store.removeCalendar(eventCalendar, commit: true) }
        try await body(manager, store, eventCalendar)
    }

    private func makeShift() throws -> Shift {
        Shift(
            start: try date(15, 8), end: try date(15, 17),
            breakStart: try date(15, 12), breakEnd: try date(15, 13)
        )
    }

    /// What copy and paste in Calendar does: same link and notes, new time.
    private func copyEvent(of shift: Shift, daysLater days: Int, store: EKEventStore, calendar: EKCalendar) throws {
        let source = try #require(events(store, calendar).first)
        let copy = EKEvent(eventStore: store)
        copy.calendar = calendar
        copy.title = source.title
        copy.startDate = source.startDate.addingTimeInterval(TimeInterval(days * 24 * 3600))
        copy.endDate = source.endDate.addingTimeInterval(TimeInterval(days * 24 * 3600))
        copy.url = source.url
        copy.notes = source.notes
        try store.save(copy, span: .thisEvent, commit: true)
    }

    private func events(_ store: EKEventStore, _ calendar: EKCalendar) throws -> [EKEvent] {
        store.events(matching: store.predicateForEvents(
            withStart: try date(1, 0), end: try date(30, 0), calendars: [calendar]
        ))
    }

    private func fetch(_ manager: CalendarManager) async throws -> [CalendarShift] {
        try await manager.fetchShifts(from: try date(1, 0), to: try date(30, 0))
    }

    private func date(_ day: Int, _ hour: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour)))
    }
}
