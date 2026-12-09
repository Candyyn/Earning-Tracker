import Foundation
import SwiftData

/// A stored pay period. `PaySettings` stays the value type the app computes
/// with; this record is only its persistent form.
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

    init(_ settings: PaySettings) {
        id = settings.id
        startRange = settings.startRange
        endRange = settings.endRange
        hourlyRate = settings.hourlyRate
        vacationBonusRate = settings.vacationBonusRate
        taxModeRaw = settings.taxMode.rawValue
        taxRate = settings.taxRate
        municipalTaxRate = settings.municipalTaxRate
        expectedMonthlyHours = settings.expectedMonthlyHours
        obProfileRaw = settings.obProfile.rawValue
        customOB = settings.customOB
    }

    func update(from settings: PaySettings) {
        startRange = settings.startRange
        endRange = settings.endRange
        hourlyRate = settings.hourlyRate
        vacationBonusRate = settings.vacationBonusRate
        taxModeRaw = settings.taxMode.rawValue
        taxRate = settings.taxRate
        municipalTaxRate = settings.municipalTaxRate
        expectedMonthlyHours = settings.expectedMonthlyHours
        obProfileRaw = settings.obProfile.rawValue
        customOB = settings.customOB
    }

    @MainActor var paySettings: PaySettings {
        var settings = PaySettings(
            id: id,
            hourlyRate: hourlyRate,
            vacationBonusRate: vacationBonusRate,
            taxMode: TaxMode(rawValue: taxModeRaw) ?? .table,
            taxRate: taxRate,
            municipalTaxRate: municipalTaxRate,
            expectedMonthlyHours: expectedMonthlyHours,
            obProfile: OBProfile(rawValue: obProfileRaw) ?? .monthlySalaryDivisors,
            customOB: customOB,
            startRange: startRange,
            endRange: endRange
        )
        settings.recalculateRates()
        return settings
    }
}

/// Persistence for pay periods, so tests can run without SwiftData.
@MainActor
protocol PaySettingsStoring: AnyObject {
    /// The stored periods, or an empty array when none have been saved yet.
    func load() throws -> [PaySettings]
    func save(_ settings: [PaySettings]) throws
}

@MainActor
final class SwiftDataPaySettingsStore: PaySettingsStoring {
    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func load() throws -> [PaySettings] {
        let descriptor = FetchDescriptor<PayPeriodRecord>(sortBy: [SortDescriptor(\.startRange)])
        return try modelContext.fetch(descriptor).map(\.paySettings)
    }

    func save(_ settings: [PaySettings]) throws {
        let existing = try modelContext.fetch(FetchDescriptor<PayPeriodRecord>())
        var recordsByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })

        for setting in settings {
            if let record = recordsByID.removeValue(forKey: setting.id) {
                record.update(from: setting)
            } else {
                modelContext.insert(PayPeriodRecord(setting))
            }
        }
        for removed in recordsByID.values {
            modelContext.delete(removed)
        }
        try modelContext.save()
    }
}

/// Keeps pay periods in memory only; used by tests and previews.
@MainActor
final class InMemoryPaySettingsStore: PaySettingsStoring {
    private(set) var stored: [PaySettings] = []

    init(_ settings: [PaySettings] = []) {
        stored = settings
    }

    func load() throws -> [PaySettings] { stored }
    func save(_ settings: [PaySettings]) throws { stored = settings }
}
