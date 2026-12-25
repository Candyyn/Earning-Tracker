import Foundation
import SwiftData
import Testing
@testable import LiveTracker

/// The app says a change was not saved, so it must not show up or be saved
/// together with a later one either.
@MainActor
@Suite(.serialized)
struct FailedSaveTests {
    private final class Disk {
        var isFull = false
    }

    private struct DiskFull: Error {}

    private let start = Date(timeIntervalSince1970: 1_781_510_400) // 15 June 2026, 10:00

    private func makeRepository() throws -> (repository: ShiftRepository, disk: Disk, container: ModelContainer) {
        let container = try LiveTrackerDatabase.makeContainer(ModelConfiguration(isStoredInMemoryOnly: true))
        let disk = Disk()
        let repository = ShiftRepository(
            modelContext: container.mainContext,
            holidayService: HolidayService(),
            calendarService: MockCalendarService(),
            writeChanges: { context in
                if disk.isFull { throw DiskFull() }
                try context.save()
            }
        )
        return (repository, disk, container)
    }

    /// What is really stored, seen from a context of its own.
    private func stored(in container: ModelContainer) throws -> [Shift] {
        try ModelContext(container).fetch(FetchDescriptor<Shift>())
    }

    @Test func anEditIsUndone() throws {
        let (repository, disk, container) = try makeRepository()
        let end = start.addingTimeInterval(8 * 3600)
        let shift = Shift(start: start, end: end)
        try repository.insert(shift)

        disk.isFull = true
        shift.end = end.addingTimeInterval(3600)
        shift.breakStart = start.addingTimeInterval(3600)
        #expect(throws: DiskFull.self) { try repository.save() }

        #expect(shift.end == end)
        #expect(shift.breakStart == nil)
        disk.isFull = false
        try repository.save()
        #expect(try stored(in: container).map(\.end) == [end])
    }

    @Test func aNewShiftIsNotKept() throws {
        let (repository, disk, container) = try makeRepository()
        disk.isFull = true
        #expect(throws: DiskFull.self) {
            try repository.insert(Shift(start: start, end: start.addingTimeInterval(3600)))
        }

        disk.isFull = false
        try repository.save()
        #expect(try repository.latestShift() == nil)
        #expect(try stored(in: container).isEmpty)
    }

    @Test func aDeletedShiftComesBack() throws {
        let (repository, disk, container) = try makeRepository()
        let shift = Shift(start: start, end: start.addingTimeInterval(3600))
        let id = shift.id
        try repository.insert(shift)

        disk.isFull = true
        #expect(throws: DiskFull.self) { try repository.delete(shift) }

        #expect(try repository.shift(withID: id) != nil)
        disk.isFull = false
        try repository.save()
        #expect(try stored(in: container).map(\.id) == [id])
    }

    @Test func settingsGoBackToWhatIsStored() throws {
        let store = InMemoryPaySettingsStore()
        let defaults = try #require(UserDefaults(suiteName: "FailedSaveTests.\(UUID().uuidString)"))
        let settings = SettingsViewModel(defaults: defaults, store: store)
        let id = try #require(settings.settings.first?.id)
        let june = WorkMonth(year: 2026, month: 6)
        settings.updateHourlyRate(for: id, to: 180)

        store.saveError = DiskFull()
        settings.updateHourlyRate(for: id, to: 250)
        #expect(settings.settings.first?.hourlyRate == 180)
        #expect(settings.persistenceError != nil)
        settings.updateHours(in: june, to: 120)
        #expect(settings.monthHours.isEmpty)
        settings.setTaxAdjustment(rate: 0, from: june)
        #expect(settings.taxAdjustments.isEmpty)

        store.saveError = nil
        settings.updateHours(in: june, to: 120)
        #expect(settings.persistenceError == nil)
        #expect(settings.monthHours == [june: 120])
        #expect(store.stored.first?.hourlyRate == 180)
    }

    /// Settings moved from an older version are kept in use even if they cannot
    /// be stored yet, and stay where they were for the next launch.
    @Test func settingsFromOlderVersionsAreNotLostWhenTheyCannotBeMoved() throws {
        let store = InMemoryPaySettingsStore()
        store.saveError = DiskFull()
        let defaults = try #require(UserDefaults(suiteName: "FailedSaveTests.\(UUID().uuidString)"))
        var legacy = SettingsViewModel.makeDefault()
        legacy.hourlyRate = 215
        defaults.set(try JSONEncoder().encode([legacy]), forKey: SettingsViewModel.legacySettingsKey)

        let settings = SettingsViewModel(defaults: defaults, store: store)

        #expect(settings.settings.first?.hourlyRate == 215)
        #expect(defaults.data(forKey: SettingsViewModel.legacySettingsKey) != nil)
    }
}
