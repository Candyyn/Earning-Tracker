import Foundation
import SwiftData
import Testing
@testable import LiveTracker

/// The models as they were in version 1.3 from December 2026 and before, when
/// the database had no version. Names must match the current ones.
private enum UnversionedModels {
    @Model
    final class Shift {
        var id: UUID
        var start: Date
        var end: Date
        var breakStart: Date?
        var breakEnd: Date?
        var breakPaid: Bool
        var calendarEventId: String?
        var calendarSyncIdentifier: String?
        var dominantShiftType: ShiftType?

        init(id: UUID, start: Date, end: Date) {
            self.id = id
            self.start = start
            self.end = end
            breakPaid = false
        }
    }

    @Model
    final class PayPeriodRecord {
        @Attribute(.unique) var id: UUID
        var startRange: Date
        var endRange: Date
        var hourlyRate: Decimal
        var vacationBonusRate: Decimal
        var taxModeRaw: String
        var taxRate: Decimal
        var municipalTaxRate: Decimal
        var expectedMonthlyHours: Decimal
        var obProfileRaw: String
        var customOB: OBSupplements

        init(id: UUID, hourlyRate: Decimal) {
            self.id = id
            startRange = .distantPast
            endRange = .distantFuture
            self.hourlyRate = hourlyRate
            vacationBonusRate = 0
            taxModeRaw = "flat"
            taxRate = 0
            municipalTaxRate = 0
            expectedMonthlyHours = 160
            obProfileRaw = "custom"
            customOB = OBSupplements()
        }
    }
}

@MainActor
@Suite(.serialized)
struct DatabaseUpgradeTests {
    private func withDatabase(_ body: (ModelConfiguration) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DatabaseUpgradeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(ModelConfiguration(url: folder.appending(path: "test.store")))
    }

    @Test func aDatabaseFromBeforeVersionsKeepsItsData() throws {
        try withDatabase { configuration in
            let shiftID = UUID()
            let periodID = UUID()
            do {
                let old = try ModelContainer(
                    for: UnversionedModels.Shift.self, UnversionedModels.PayPeriodRecord.self,
                    configurations: configuration
                )
                let context = ModelContext(old)
                context.insert(UnversionedModels.Shift(id: shiftID, start: .now, end: .now.addingTimeInterval(3600)))
                context.insert(UnversionedModels.PayPeriodRecord(id: periodID, hourlyRate: 187))
                try context.save()
            }

            // Upgraded the first time, and opened as version 1 the second.
            for _ in 0..<2 {
                let context = ModelContext(try LiveTrackerDatabase.makeContainer(configuration))
                #expect(try context.fetch(FetchDescriptor<Shift>()).map(\.id) == [shiftID])
                let period = try #require(try context.fetch(FetchDescriptor<PayPeriodRecord>()).first)
                #expect(period.id == periodID)
                #expect(period.hourlyRate == 187)
                #expect(period.payTypeRaw == "hourly")
            }
        }
    }

    @Test func aDatabaseFromTheVersionBeforeOpensUnchanged() throws {
        try withDatabase { configuration in
            let shift = Shift(start: .now, end: .now.addingTimeInterval(3600))
            let id = shift.id
            do {
                let old = try ModelContainer(
                    for: Shift.self, PayPeriodRecord.self, MonthHoursRecord.self, TaxAdjustmentRecord.self,
                    configurations: configuration
                )
                let context = ModelContext(old)
                context.insert(shift)
                try context.save()
            }

            let context = ModelContext(try LiveTrackerDatabase.makeContainer(configuration))
            #expect(try context.fetch(FetchDescriptor<Shift>()).map(\.id) == [id])
        }
    }
}
