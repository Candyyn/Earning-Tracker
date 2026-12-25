import EventKit
import Foundation

/// A calendar the user can pick for their shifts.
nonisolated struct CalendarChoice: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let accountTitle: String
}

/// Remembers which calendar holds the shifts. Kept apart from EventKit, so the
/// interface can show the choice without waiting for it.
nonisolated struct CalendarBindingStore: Sendable {
    struct Binding: Codable, Equatable {
        let calendarIdentifier: String
        let sourceIdentifier: String
        let sourceTitle: String
        /// Missing in bindings saved before any calendar could be chosen.
        let calendarTitle: String?
    }

    private static let bindingKey = "CalendarSync.iCloudBinding.v1"
    private static let calendarChangedKey = "CalendarSync.createdNewCalendar.v1"

    /// `UserDefaults` is documented as thread-safe but not marked `Sendable`.
    nonisolated(unsafe) let defaults: UserDefaults

    /// True after the shifts calendar was created or replaced. Event links on
    /// local shifts then point elsewhere and must be uploaded again.
    var calendarChanged: Bool {
        defaults.bool(forKey: Self.calendarChangedKey)
    }

    func setCalendarChanged(_ changed: Bool) {
        if changed {
            defaults.set(true, forKey: Self.calendarChangedKey)
        } else {
            defaults.removeObject(forKey: Self.calendarChangedKey)
        }
    }

    var selectedCalendarTitle: String? {
        load().map { $0.calendarTitle ?? CalendarLocator.defaultCalendarTitle }
    }

    func load() -> Binding? {
        guard let data = defaults.data(forKey: Self.bindingKey) else { return nil }
        return try? JSONDecoder().decode(Binding.self, from: data)
    }

    func save(_ binding: Binding) {
        guard let data = try? JSONEncoder().encode(binding) else { return }
        defaults.set(data, forKey: Self.bindingKey)
    }
}

/// Finds and remembers the one calendar that holds LiveTracker's shifts.
///
/// The calendar identifier is a locator, not the source of identity. EventKit
/// can replace identifiers during a full account sync, so the remembered
/// account and calendar title are used as a constrained recovery path.
/// Belongs to `CalendarEventStore` and is only used from there.
nonisolated final class CalendarLocator {
    static let defaultCalendarTitle = "Arbetspass"

    private typealias Binding = CalendarBindingStore.Binding

    private let store: EKEventStore
    private let bindings: CalendarBindingStore

    init(store: EKEventStore, bindings: CalendarBindingStore) {
        self.store = store
        self.bindings = bindings
    }

    var hasFullAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// Writable calendars in the accounts LiveTracker syncs with.
    func availableCalendars() throws -> [CalendarChoice] {
        guard hasFullAccess else { throw CalendarManagerError.accessDenied }
        let sourceIDs = Set(availableSyncSources().map(\.sourceIdentifier))
        return store.calendars(for: .event)
            .filter { isWritableSyncCalendar($0, syncSourceIDs: sourceIDs) }
            .map { CalendarChoice(id: $0.calendarIdentifier, title: $0.title, accountTitle: $0.source.title) }
            .sorted { ($0.title, $0.accountTitle) < ($1.title, $1.accountTitle) }
    }

    /// Uses the calendar with `identifier`, or a new "Arbetspass" calendar
    /// when `identifier` is nil.
    @discardableResult
    func selectCalendar(identifier: String?) throws -> EKCalendar {
        guard hasFullAccess else { throw CalendarManagerError.accessDenied }
        let previous = bindings.load()

        let calendar: EKCalendar
        if let identifier {
            let sourceIDs = Set(availableSyncSources().map(\.sourceIdentifier))
            guard let chosen = store.calendar(withIdentifier: identifier),
                  isWritableSyncCalendar(chosen, syncSourceIDs: sourceIDs) else {
                throw CalendarManagerError.calendarBindingUnavailable
            }
            calendar = chosen
        } else {
            calendar = try createDefaultCalendar()
        }

        if previous?.calendarIdentifier != calendar.calendarIdentifier {
            persistBinding(for: calendar)
            // Only a switch away from an earlier calendar strands event links.
            if previous != nil || identifier == nil {
                bindings.setCalendarChanged(true)
            }
        }
        return calendar
    }

    /// The bound calendar, binding automatically when the choice is obvious:
    /// exactly one "Arbetspass" calendar, or none and a single account.
    func shiftsCalendar() throws -> EKCalendar {
        guard hasFullAccess else { throw CalendarManagerError.accessDenied }

        if let binding = bindings.load() {
            return try boundCalendar(binding)
        }

        let syncSources = availableSyncSources()
        guard !syncSources.isEmpty else {
            throw CalendarManagerError.iCloudSourceUnavailable
        }

        let existing = syncSources.flatMap {
            $0.calendars(for: .event).filter {
                $0.title == Self.defaultCalendarTitle && $0.allowsContentModifications
            }
        }
        if existing.count == 1, let calendar = existing.first {
            persistBinding(for: calendar)
            return calendar
        }
        guard existing.isEmpty, syncSources.count == 1 else {
            throw CalendarManagerError.calendarChoiceNeeded
        }
        return try selectCalendar(identifier: nil)
    }

    private func boundCalendar(_ binding: Binding) throws -> EKCalendar {
        let title = binding.calendarTitle ?? Self.defaultCalendarTitle
        let syncSourceIDs = Set(availableSyncSources().map(\.sourceIdentifier))
        if let bound = store.calendar(withIdentifier: binding.calendarIdentifier),
           isWritableSyncCalendar(bound, syncSourceIDs: syncSourceIDs),
           bound.title == title {
            persistBinding(for: bound, replacing: binding)
            return bound
        }

        let recovered = store.calendars(for: .event).filter {
            isWritableSyncCalendar($0, syncSourceIDs: syncSourceIDs)
                && $0.title == title
                && (
                    $0.source.sourceIdentifier == binding.sourceIdentifier
                        || $0.source.title == binding.sourceTitle
                )
        }
        guard recovered.count == 1, let calendar = recovered.first else {
            throw CalendarManagerError.calendarBindingUnavailable
        }
        persistBinding(for: calendar)
        return calendar
    }

    private func createDefaultCalendar() throws -> EKCalendar {
        let sources = availableSyncSources()
        guard let source = sources.first else {
            throw CalendarManagerError.iCloudSourceUnavailable
        }
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = Self.defaultCalendarTitle
        calendar.source = source
        try store.saveCalendar(calendar, commit: true)
        return calendar
    }

    private func isICloudSource(_ source: EKSource) -> Bool {
        source.sourceType == .calDAV
            && source.title.localizedCaseInsensitiveContains("icloud")
    }

    /// iCloud remains mandatory on devices. EventKit simulators commonly have
    /// no iCloud account, so a local source is accepted there for development.
    private func availableSyncSources() -> [EKSource] {
        let iCloudSources = store.sources.filter(isICloudSource)
        if !iCloudSources.isEmpty {
            return iCloudSources
        }

        #if targetEnvironment(simulator)
        return store.sources.filter { $0.sourceType == .local }
        #else
        return []
        #endif
    }

    private func isWritableSyncCalendar(_ calendar: EKCalendar, syncSourceIDs: Set<String>) -> Bool {
        calendar.allowsContentModifications
            && syncSourceIDs.contains(calendar.source.sourceIdentifier)
    }

    private func persistBinding(for calendar: EKCalendar, replacing current: Binding? = nil) {
        let binding = Binding(
            calendarIdentifier: calendar.calendarIdentifier,
            sourceIdentifier: calendar.source.sourceIdentifier,
            sourceTitle: calendar.source.title,
            calendarTitle: calendar.title
        )
        guard binding != current else { return }
        bindings.save(binding)
    }
}
