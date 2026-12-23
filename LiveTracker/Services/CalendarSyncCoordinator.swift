import Foundation
import Observation

enum CalendarSyncState: Equatable {
    case disconnected
    case denied
    case connected
    case syncing
    case failed(String)

    var title: String {
        switch self {
        case .disconnected: String(localized: "Inte ansluten")
        case .denied: String(localized: "Åtkomst nekad")
        case .connected: String(localized: "Ansluten")
        case .syncing: String(localized: "Synkar")
        case .failed: String(localized: "Synk misslyckades")
        }
    }

    var systemImage: String {
        switch self {
        case .disconnected: "calendar.badge.plus"
        case .denied: "calendar.badge.exclamationmark"
        case .connected: "calendar.badge.checkmark"
        case .syncing: "arrow.trianglehead.2.clockwise.rotate.90"
        case .failed: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90"
        }
    }
}

enum CalendarSyncCoordinatorError: LocalizedError {
    case busy

    var errorDescription: String? {
        String(localized: "En kalendersynkning pågår redan. Vänta ett ögonblick och försök igen.")
    }
}

@Observable
@MainActor
final class CalendarSyncCoordinator {
    private(set) var state: CalendarSyncState
    private(set) var isEnabled: Bool

    /// Whether the user has to do something before sync works.
    var needsAttention: Bool {
        switch state {
        case .denied, .failed: true
        case .connected: needsCalendarChoice
        case .disconnected, .syncing: false
        }
    }

    private let calendarService: CalendarProviding
    private let defaults: UserDefaults
    private var activeSync: Task<Void, Error>?
    /// Set when a sync is requested while one runs; the running sync then
    /// does one more pass instead of a second sync being started.
    private var rerunRequested = false
    private var scheduledSync: Task<Void, Never>?
    private static let enabledKey = "CalendarSyncEnabled"

    init(calendarService: CalendarProviding, defaults: UserDefaults = .standard) {
        self.calendarService = calendarService
        self.defaults = defaults
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        self.state = .disconnected
        refreshAuthorizationState()
    }

    var shouldSynchronize: Bool {
        isEnabled && calendarService.authorizationStatus == .fullAccess
    }

    func refreshAuthorizationState() {
        // Views call this whenever they appear, also in the middle of a sync.
        if activeSync != nil && shouldSynchronize {
            state = .syncing
            return
        }
        switch calendarService.authorizationStatus {
        case .fullAccess where isEnabled:
            state = .connected
        case .denied:
            state = .denied
        case .notDetermined, .fullAccess, .unavailable:
            state = .disconnected
        }
    }

    func connect() async throws {
        state = .syncing
        do {
            try await calendarService.requestAccess()
            isEnabled = true
            defaults.set(true, forKey: Self.enabledKey)
            refreshAuthorizationState()
        } catch {
            isEnabled = false
            defaults.set(false, forKey: Self.enabledKey)
            refreshAuthorizationState()
            if calendarService.authorizationStatus != .denied {
                state = .failed(error.localizedDescription)
            }
            throw error
        }
    }

    func disconnect() {
        isEnabled = false
        defaults.set(false, forKey: Self.enabledKey)
        refreshAuthorizationState()
    }

    func setCalendarChangeHandler(_ handler: (@MainActor () -> Void)?) {
        calendarService.setChangeHandler(handler)
    }

    // MARK: - Calendar choice

    var selectedCalendarTitle: String? {
        calendarService.selectedCalendarTitle
    }

    var selectedCalendarIdentifier: String? {
        calendarService.selectedCalendarIdentifier
    }

    /// Connected, but several calendars could hold shifts and none is chosen.
    var needsCalendarChoice: Bool {
        shouldSynchronize && calendarService.selectedCalendarTitle == nil
    }

    func availableCalendars() throws -> [CalendarChoice] {
        try calendarService.availableCalendars()
    }

    /// Switches calendars; nil creates a new "Arbetspass" calendar. Waits for
    /// a running sync so the switch cannot land in the middle of one.
    func selectCalendar(identifier: String?) async throws {
        await waitUntilIdle()
        try calendarService.selectCalendar(identifier: identifier)
    }

    /// Runs `operation` as a sync after `delay`, coalescing bursts of calendar
    /// change notifications. If a sync is already running it is asked to run
    /// once more when it finishes, so the latest change is never missed.
    func requestSync(
        after delay: Duration = .milliseconds(750),
        _ operation: @escaping @MainActor () async throws -> Void
    ) {
        guard shouldSynchronize else { return }
        scheduledSync?.cancel()
        scheduledSync = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            if self.activeSync != nil {
                self.rerunRequested = true
                return
            }
            try? await self.performSync(operation)
        }
    }

    func performSync(
        _ operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        guard shouldSynchronize else {
            refreshAuthorizationState()
            return
        }

        if let activeSync {
            try await activeSync.value
            return
        }

        state = .syncing
        let task = Task { @MainActor in
            // Cleared inside the task so anyone awaiting it resumes with the
            // coordinator already idle.
            defer { self.activeSync = nil }
            repeat {
                self.rerunRequested = false
                try await operation()
            } while self.rerunRequested
        }
        activeSync = task
        do {
            try await task.value
            // The user may have disconnected while it ran.
            refreshAuthorizationState()
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    /// Suspends until no sync is running. Callers that then mutate the
    /// calendar without suspending again cannot overlap a sync.
    func waitUntilIdle() async {
        while let activeSync {
            _ = try? await activeSync.value
        }
    }

    func performMutation<T>(_ operation: () throws -> T) throws -> T {
        guard activeSync == nil else {
            throw CalendarSyncCoordinatorError.busy
        }
        state = .syncing
        do {
            let result = try operation()
            refreshAuthorizationState()
            return result
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }
    }
}
