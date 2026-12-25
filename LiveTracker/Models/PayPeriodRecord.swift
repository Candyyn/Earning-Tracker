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
    // Added after the first release of this model; the defaults let existing
    // stores migrate automatically.
    var obDayStart: Int = 480
    var obEveningStart: Int = 1080
    var obNightStart: Int = 0
    var obWeekendStart: Int = 7200
    var obWeekendEnd: Int = 10080
    var payTypeRaw: String = "hourly"
    var monthlySalary: Decimal = 0
    /// Zero until saved by a version that has the setting.
    var employmentRate: Decimal = 0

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
        obWindows = settings.obWindows
        payTypeRaw = settings.payType.rawValue
        monthlySalary = settings.monthlySalary
        employmentRate = settings.employmentRate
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
        obWindows = settings.obWindows
        payTypeRaw = settings.payType.rawValue
        monthlySalary = settings.monthlySalary
        employmentRate = settings.employmentRate
    }

    private var obWindows: OBWindows {
        get {
            OBWindows(
                dayStart: obDayStart,
                eveningStart: obEveningStart,
                nightStart: obNightStart,
                weekendStart: obWeekendStart,
                weekendEnd: obWeekendEnd
            )
        }
        set {
            obDayStart = newValue.dayStart
            obEveningStart = newValue.eveningStart
            obNightStart = newValue.nightStart
            obWeekendStart = newValue.weekendStart
            obWeekendEnd = newValue.weekendEnd
        }
    }

    @MainActor var paySettings: PaySettings {
        let payType = PayType(rawValue: payTypeRaw) ?? .hourly
        var settings = PaySettings(
            id: id,
            payType: payType,
            hourlyRate: hourlyRate,
            monthlySalary: monthlySalary,
            vacationBonusRate: vacationBonusRate,
            taxMode: TaxMode(rawValue: taxModeRaw) ?? .table,
            taxRate: taxRate,
            municipalTaxRate: municipalTaxRate,
            expectedMonthlyHours: expectedMonthlyHours,
            employmentRate: employmentRate > 0
                ? employmentRate
                : PaySettings.employmentRate(payType: payType, monthlyHours: expectedMonthlyHours),
            obProfile: OBProfile(rawValue: obProfileRaw) ?? .monthlySalaryDivisors,
            customOB: customOB,
            obWindows: obWindows,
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
    func loadMonthHours() throws -> [WorkMonth: Decimal]
    func saveMonthHours(_ hours: [WorkMonth: Decimal]) throws
    /// Tax decisions: the share withheld, by the first month it applies.
    func loadTaxAdjustments() throws -> [WorkMonth: Decimal]
    func saveTaxAdjustments(_ rates: [WorkMonth: Decimal]) throws
}

@MainActor
final class SwiftDataPaySettingsStore: PaySettingsStoring {
    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    /// Saves, or undoes every pending change so none of it is saved later.
    private func commit() throws {
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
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
        try commit()
    }

    func loadMonthHours() throws -> [WorkMonth: Decimal] {
        let records = try modelContext.fetch(FetchDescriptor<MonthHoursRecord>())
        return Dictionary(records.map { (WorkMonth(key: $0.monthKey), $0.hours) }) { first, _ in first }
    }

    func saveMonthHours(_ hours: [WorkMonth: Decimal]) throws {
        var remaining = hours
        for record in try modelContext.fetch(FetchDescriptor<MonthHoursRecord>()) {
            if let value = remaining.removeValue(forKey: WorkMonth(key: record.monthKey)) {
                record.hours = value
            } else {
                modelContext.delete(record)
            }
        }
        for (month, value) in remaining {
            modelContext.insert(MonthHoursRecord(month: month, hours: value))
        }
        try commit()
    }

    func loadTaxAdjustments() throws -> [WorkMonth: Decimal] {
        let records = try modelContext.fetch(FetchDescriptor<TaxAdjustmentRecord>())
        return Dictionary(records.map { (WorkMonth(key: $0.monthKey), $0.rate) }) { first, _ in first }
    }

    func saveTaxAdjustments(_ rates: [WorkMonth: Decimal]) throws {
        var remaining = rates
        for record in try modelContext.fetch(FetchDescriptor<TaxAdjustmentRecord>()) {
            if let rate = remaining.removeValue(forKey: WorkMonth(key: record.monthKey)) {
                record.rate = rate
            } else {
                modelContext.delete(record)
            }
        }
        for (month, rate) in remaining {
            modelContext.insert(TaxAdjustmentRecord(month: month, rate: rate))
        }
        try commit()
    }
}

/// Keeps pay periods in memory only; used by tests and previews.
@MainActor
final class InMemoryPaySettingsStore: PaySettingsStoring {
    private(set) var stored: [PaySettings] = []
    /// Makes every save fail, for tests.
    var saveError: Error?

    init(_ settings: [PaySettings] = []) {
        stored = settings
    }

    func load() throws -> [PaySettings] { stored }
    func save(_ settings: [PaySettings]) throws {
        if let saveError { throw saveError }
        stored = settings
    }

    private var monthHours: [WorkMonth: Decimal] = [:]
    func loadMonthHours() throws -> [WorkMonth: Decimal] { monthHours }
    func saveMonthHours(_ hours: [WorkMonth: Decimal]) throws {
        if let saveError { throw saveError }
        monthHours = hours
    }

    private var taxAdjustments: [WorkMonth: Decimal] = [:]
    func loadTaxAdjustments() throws -> [WorkMonth: Decimal] { taxAdjustments }
    func saveTaxAdjustments(_ rates: [WorkMonth: Decimal]) throws {
        if let saveError { throw saveError }
        taxAdjustments = rates
    }
}
