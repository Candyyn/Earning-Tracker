//
//  SettingsViewModel.swift
//  Tracker
//
//  Created by Emil Magnusson on 2025-08-11.
//

import Foundation
import Observation

@Observable
@MainActor
final class SettingsViewModel {
    var settings: [PaySettings] {
        didSet {
            persist({ try store.save(settings) }, orUndo: { settings = oldValue })
        }
    }

    /// Hours for months that differ from the pay period's usual hours.
    private(set) var monthHours: [WorkMonth: Decimal] = [:] {
        didSet {
            persist({ try store.saveMonthHours(monthHours) }, orUndo: { monthHours = oldValue })
        }
    }
    
    private var taxAdjustmentRates: [WorkMonth: Decimal] = [:] {
        didSet {
            persist({ try store.saveTaxAdjustments(taxAdjustmentRates) }, orUndo: { taxAdjustmentRates = oldValue })
        }
    }

    /// For a draft: the settings it was made from. Tax decisions are not part
    /// of a pay period, so a draft always uses the saved ones.
    @ObservationIgnored private var original: SettingsViewModel?

    var showEarned: Bool {
        didSet { defaults.set(showEarned, forKey: "ShowEarned") }
    }

    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Self.onboardingKey) }
    }
    static let onboardingKey = "Onboarding.completed.v1"

    var persistenceError: String?
    var periodErrorMessage: String?
    private(set) var revision: UInt64 = 0
    @ObservationIgnored private var isUndoing = false
    /// While loading, a failed save keeps what was loaded: going back to the
    /// defaults would let the next change overwrite the real settings.
    @ObservationIgnored private var isLoading = true

    private let defaults: UserDefaults
    private let store: PaySettingsStoring
    static let legacySettingsKey = "PaySettings"
    static let unreadableBackupKey = "PaySettings.unreadableBackup"
    /// Settings with a month's own hours applied, for one `revision` of the
    /// settings and of the shifts.
    @ObservationIgnored private var adjustedSettings: [AdjustedKey: PaySettings] = [:]
    @ObservationIgnored private var salaryParts: [AdjustedKey: SalaryMonthPart] = [:]
    @ObservationIgnored private var adjustedRevision: UInt64 = 0
    @ObservationIgnored private var adjustedShiftRevision: UInt64 = 0
    @ObservationIgnored private var scheduledHours: (DateInterval) -> Double = { _ in 0 }
    @ObservationIgnored private var shiftRevision: () -> UInt64 = { 0 }

    private struct AdjustedKey: Hashable {
        let periodID: UUID
        let month: WorkMonth
    }

    @ObservationIgnored private var changeHandler: (() -> Void)?
    
    /// - Parameters:
    ///   - defaults: Holds display preferences, and pay settings saved by
    ///     older versions that are moved into `store` on first launch.
    ///   - store: Where pay periods live. Defaults to an in-memory store.
    init(defaults: UserDefaults = .standard, store: PaySettingsStoring? = nil) {
        self.defaults = defaults
        self.store = store ?? InMemoryPaySettingsStore()
        self.showEarned = defaults.object(forKey: "ShowEarned") as? Bool ?? true
        self.hasCompletedOnboarding = defaults.bool(forKey: Self.onboardingKey)
        
        self.settings = [Self.makeDefault()]
        defer {
            isLoading = false
            // People who set up pay before first-run setup existed skip it.
            if !hasCompletedOnboarding && hasConfiguredPay {
                hasCompletedOnboarding = true
            }
        }

        do {
            monthHours = try self.store.loadMonthHours()
            taxAdjustmentRates = try self.store.loadTaxAdjustments()
            let stored = try self.store.load()
            if !stored.isEmpty {
                settings = try Self.normalized(stored)
                return
            }
        } catch {
            persistenceError = String(localized: "Dina löneinställningar kunde inte läsas och standardvärden används. (\(error.localizedDescription))")
            return
        }

        migrateLegacySettings()
    }

    /// Moves pay settings that older versions kept in UserDefaults into the
    /// store, then removes them from UserDefaults.
    private func migrateLegacySettings() {
        guard let data = defaults.data(forKey: Self.legacySettingsKey) else { return }
        do {
            settings = try Self.decodeSettings(from: data) // saves to the store
            if persistenceError == nil {
                defaults.removeObject(forKey: Self.legacySettingsKey)
            }
        } catch {
            // Keep the unreadable data where it can still be recovered.
            defaults.set(data, forKey: Self.unreadableBackupKey)
            defaults.removeObject(forKey: Self.legacySettingsKey)
            persistenceError = String(localized: "Dina löneinställningar kunde inte läsas och standardvärden används. En kopia av de sparade inställningarna har behållits. (\(error.localizedDescription))")
        }
    }

    /// True once any pay period has a wage; first-run setup is skipped then.
    var hasConfiguredPay: Bool {
        settings.contains { $0.hasPay }
    }
    
    /// The settings that apply at `date`. A monthly salary is spread over that
    /// month's hours. The tax table's level for hourly pay follows the hours of
    /// the shifts in the month, so no hours have to be entered.
    func paySettings(for date: Date) -> PaySettings? {
        guard var period = payPeriod(for: date) else { return nil }
        let month = WorkMonth(containing: date)
        period.adjustedTaxRate = taxAdjustment(in: month)?.rate
        if period.payType == .monthly {
            return salaryPart(of: period, in: month)?.settings ?? period
        }
        guard period.taxMode == .table else { return period }

        dropOutdatedAdjustments()
        let key = AdjustedKey(periodID: period.id, month: month)
        if let cached = adjustedSettings[key] { return cached }
        var adjusted = period
        // A month without shifts has no level yet, so it keeps the usual one.
        let hours = Decimal(scheduledHours(month.interval))
        if hours > 0 {
            adjusted.expectedMonthlyHours = hours
        }
        // The year the hours are worked in decides the tax, not today's year.
        adjusted.recalculateRates(incomeYear: month.year)
        adjustedSettings[key] = adjusted
        return adjusted
    }

    private func dropOutdatedAdjustments() {
        let shiftRevision = shiftRevision()
        let revision = revision &+ (original?.revision ?? 0)
        guard adjustedRevision != revision || adjustedShiftRevision != shiftRevision else { return }
        adjustedSettings.removeAll()
        salaryParts.removeAll()
        adjustedRevision = revision
        adjustedShiftRevision = shiftRevision
    }

    private func salaryPart(of period: PaySettings, in month: WorkMonth) -> SalaryMonthPart? {
        dropOutdatedAdjustments()
        let key = AdjustedKey(periodID: period.id, month: month)
        if let cached = salaryParts[key] { return cached }
        var period = period
        period.adjustedTaxRate = taxAdjustment(in: month)?.rate
        let part = SalaryMonthPart(
            period: period,
            month: month,
            monthHours: monthHours[month],
            scheduledHours: scheduledHours
        )
        salaryParts[key] = part
        return part
    }

    /// The part of a month's fixed salary that its shifts do not earn. Added to
    /// the shifts' pay, it makes the month the full salary plus OB.
    func unscheduledSalary(in month: WorkMonth) -> EarningsBreakdown {
        settings.reduce(into: EarningsBreakdown()) { total, period in
            guard period.payType == .monthly, period.hasPay,
                  let part = salaryPart(of: period, in: month) else { return }
            total += part.unscheduledPay
        }
    }

    /// Tells salary calculations how many hours are scheduled. `revision` must
    /// change whenever the shifts do.
    func setSchedule(hours: @escaping (DateInterval) -> Double, revision: @escaping () -> UInt64) {
        scheduledHours = hours
        shiftRevision = revision
        adjustedSettings.removeAll()
        salaryParts.removeAll()
    }

    /// A period's settings with rates as they are now, or in the closest month
    /// the period covers.
    func currentRates(for id: UUID, now: Date = .now) -> PaySettings? {
        guard let period = settings.first(where: { $0.id == id }) else { return nil }
        return paySettings(for: min(max(now, period.startRange), period.endRange.addingTimeInterval(-1)))
    }

    /// The period that applies now, or the latest one when none does.
    var currentPayPeriodID: UUID? {
        (payPeriod(for: .now) ?? settings.max { $0.startRange < $1.startRange })?.id
    }

    private func payPeriod(for date: Date) -> PaySettings? {
        settings.first { $0.startRange <= date && date < $0.endRange }
    }

    /// The hours used for a month without its own value.
    func usualHours(in month: WorkMonth) -> Decimal {
        let employmentRate = payPeriod(for: month.start)?.employmentRate ?? 1
        return Decimal(SwedishWorkdays.count(in: month.interval)) * SwedishWorkdays.hoursPerDay * employmentRate
    }

    /// Sets the hours for one month; nil or zero goes back to the usual hours.
    func updateHours(in month: WorkMonth, to hours: Decimal?) {
        let value = hours.map { $0.clamped(to: 0...400) } ?? 0
        let new = value > 0 ? value : nil
        guard monthHours[month] != new else { return }
        monthHours[month] = new
    }

    func setChangeHandler(_ handler: @escaping () -> Void) {
        changeHandler = handler
    }

    // MARK: - Tax decisions

    /// Decisions about jämkning, oldest first.
    var taxAdjustments: [TaxAdjustment] {
        original?.taxAdjustments ?? TaxAdjustment.all(from: taxAdjustmentRates)
    }

    func taxAdjustment(in month: WorkMonth) -> TaxAdjustment? {
        taxAdjustments.first { $0.applies(in: month) }
    }

    /// Saves a decision, moving it when `replacing` is another month.
    func setTaxAdjustment(rate: Decimal, from month: WorkMonth, replacing previous: WorkMonth? = nil) {
        var rates = taxAdjustmentRates
        if let previous { rates[previous] = nil }
        rates[month] = rate.clamped(to: 0...1)
        taxAdjustmentRates = rates
    }

    func removeTaxAdjustment(from month: WorkMonth) {
        taxAdjustmentRates[month] = nil
    }

    // MARK: - Changing pay

    /// A separate copy of one pay period for an edit page. Changes to it are
    /// not saved.
    func makeDraft(of id: UUID) -> SettingsViewModel? {
        guard let period = settings.first(where: { $0.id == id }) else { return nil }
        return SettingsViewModel(draft: period, of: self)
    }

    private init(draft period: PaySettings, of original: SettingsViewModel) {
        self.original = original
        defaults = original.defaults
        store = InMemoryPaySettingsStore()
        showEarned = original.showEarned
        hasCompletedOnboarding = true
        settings = [period]
        monthHours = original.monthHours
        scheduledHours = original.scheduledHours
        shiftRevision = original.shiftRevision
        isLoading = false
    }

    func hasShifts(in id: UUID) -> Bool {
        guard let period = settings.first(where: { $0.id == id }), period.startRange < period.endRange else { return false }
        return scheduledHours(DateInterval(start: period.startRange, end: period.endRange)) > 0
    }

    /// Replaces a period's pay for its whole length.
    func correctPay(for id: UUID, to edited: PaySettings) {
        updateSetting(for: id) { $0 = edited.withDates(of: $0) }
    }

    /// Uses the edited pay from `date` until the period ends. What applied
    /// before stays as it was.
    @discardableResult
    func changePay(for id: UUID, to edited: PaySettings, from date: Date, calendar: Calendar = SwedishMarket.calendar) -> UUID? {
        let start = calendar.startOfDay(for: date)
        var updated = settings.sorted { $0.startRange < $1.startRange }
        guard let index = updated.firstIndex(where: { $0.id == id }), start < updated[index].endRange else { return nil }
        guard start > updated[index].startRange else {
            correctPay(for: id, to: edited)
            return id
        }

        var new = edited.withDates(of: updated[index])
        new.id = UUID()
        new.startRange = start
        new.recalculateRates()
        updated[index].endRange = start
        updated.insert(new, at: index + 1)
        settings = updated
        return new.id
    }

    func hasPayPeriod(startingOn date: Date, calendar: Calendar = SwedishMarket.calendar) -> Bool {
        settings.contains { calendar.isDate($0.startRange, inSameDayAs: date) }
    }

    /// Adds a wage from `date`. Tax and OB carry on from the pay before it.
    @discardableResult
    func addWage(_ wage: PaySettings, from date: Date, calendar: Calendar = SwedishMarket.calendar) -> UUID? {
        let start = calendar.startOfDay(for: date)
        guard !hasPayPeriod(startingOn: start, calendar: calendar),
              var previous = settings.filter({ $0.startRange < start }).max(by: { $0.startRange < $1.startRange })
        else { return nil }

        // The last period can have been given an end; carry on from there.
        if previous.endRange <= start {
            previous.endRange = Self.fallbackEnd
            updateSetting(for: previous.id) { $0.endRange = Self.fallbackEnd }
        }
        previous.payType = wage.payType
        previous.hourlyRate = wage.hourlyRate
        previous.monthlySalary = wage.monthlySalary
        previous.vacationBonusRate = wage.vacationBonusRate
        previous.employmentRate = wage.employmentRate
        return changePay(for: previous.id, to: previous, from: start, calendar: calendar)
    }

    var selectableWageStarts: ClosedRange<Date> {
        let first = settings.map(\.startRange).min() ?? Self.fallbackStart
        return first.addingTimeInterval(24 * 3600)...Self.fallbackEnd
    }

    func deletePayPeriod(id: UUID) {
        var updated = settings.sorted { $0.startRange < $1.startRange }
        guard updated.count > 1,
              let index = updated.firstIndex(where: { $0.id == id }) else { return }

        let deleted = updated[index]
        if index > 0 {
            updated[index - 1].endRange = deleted.endRange
        } else if updated.indices.contains(index + 1) {
            updated[index + 1].startRange = deleted.startRange
        }
        updated.remove(at: index)
        settings = updated
        periodErrorMessage = nil
    }

    func updateHourlyRate(for id: UUID, to hourlyRate: Decimal) {
        updateSetting(for: id) { $0.hourlyRate = max(0, hourlyRate) }
    }

    func updatePayType(for id: UUID, to type: PayType) {
        updateSetting(for: id) { $0.switchPayType(to: type) }
    }

    func updateMonthlySalary(for id: UUID, to salary: Decimal) {
        updateSetting(for: id) { $0.monthlySalary = max(0, salary) }
    }

    func updateRate(_ keyPath: WritableKeyPath<PaySettings, Decimal>, for id: UUID, to rate: Decimal) {
        updateSetting(for: id) { $0[keyPath: keyPath] = rate.clamped(to: 0...1) }
    }

    func updateTaxMode(for id: UUID, to mode: TaxMode) {
        updateSetting(for: id) { $0.taxMode = mode }
    }

    func updateMunicipalTaxRate(for id: UUID, to rate: Decimal) {
        updateSetting(for: id) { $0.municipalTaxRate = rate.clamped(to: 0...(.exact("0.5"))) }
    }

    func updateEmploymentRate(for id: UUID, to rate: Decimal) {
        updateSetting(for: id) { $0.employmentRate = rate.clamped(to: PaySettings.minimumEmploymentRate...1) }
    }

    func updateOBProfile(for id: UUID, to profile: OBProfile) {
        updateSetting(for: id) { setting in
            // Start a custom profile from the formula's amounts, so switching
            // does not drop earnings to zero before the user has typed.
            if profile == .custom, setting.obProfile != .custom, setting.customOB == OBSupplements() {
                setting.customOB = setting.standardOB.rounded()
            }
            setting.obProfile = profile
        }
    }

    func updateCustomOB(for id: UUID, type: ShiftType, to amount: Decimal) {
        updateSetting(for: id) { $0.customOB[type] = max(0, amount) }
    }

    func updateOBWindows(for id: UUID, _ mutate: (inout OBWindows) -> Void) {
        updateSetting(for: id) { setting in
            mutate(&setting.obWindows)
            setting.obWindows = setting.obWindows.sanitized()
        }
    }

    /// Applies the same change to every pay period, used by first-run setup.
    func updateAllPeriods(_ mutate: (inout PaySettings) -> Void) {
        var updated = settings
        for index in updated.indices {
            mutate(&updated[index])
            updated[index].recalculateRates()
        }
        settings = updated
    }

    private func updateSetting(for id: UUID, _ mutate: (inout PaySettings) -> Void) {
        var updated = settings
        guard let index = updated.firstIndex(where: { $0.id == id }) else { return }
        mutate(&updated[index])
        updated[index].recalculateRates()
        settings = updated
    }

    func updateStartDate(for id: UUID, to date: Date, calendar: Calendar = SwedishMarket.calendar) {
        var updated = settings.sorted { $0.startRange < $1.startRange }
        let start = calendar.startOfDay(for: date)
        guard let index = updated.firstIndex(where: { $0.id == id }),
              start < updated[index].endRange else {
            periodErrorMessage = String(localized: "Startdatum måste vara före slutdatum.")
            return
        }

        if index > 0 {
            guard start > updated[index - 1].startRange else {
                periodErrorMessage = String(localized: "Startdatumet överlappar föregående löneperiod.")
                return
            }
            updated[index - 1].endRange = start
        }
        updated[index].startRange = start
        settings = updated
        periodErrorMessage = nil
    }

    /// Saves a change that was just made. When that fails the change is taken
    /// back, so the app never shows or calculates with settings it has not kept.
    private func persist(_ save: () throws -> Void, orUndo undo: () -> Void) {
        guard !isUndoing else { return }
        revision &+= 1
        do {
            try save()
            persistenceError = nil
        } catch {
            persistenceError = String(localized: "Dina löneinställningar kunde inte sparas: \(error.localizedDescription)")
            if !isLoading {
                isUndoing = true
                undo()
                isUndoing = false
            }
        }
        changeHandler?()
    }

    private static func decodeSettings(from data: Data) throws -> [PaySettings] {
        do {
            let settings = try normalized(JSONDecoder().decode([PaySettings].self, from: data))
            guard !settings.isEmpty else { throw SettingsDecodingError.emptySettings }
            return settings
        } catch let error as SettingsDecodingError {
            throw error
        } catch {
            var setting = try JSONDecoder().decode(PaySettings.self, from: data)
            setting.startRange = fallbackStart
            setting.endRange = fallbackEnd
            return try normalized([setting])
        }
    }

    private static func normalized(_ storedSettings: [PaySettings]) throws -> [PaySettings] {
        var result = storedSettings.sorted { $0.startRange < $1.startRange }

        for index in result.indices {
            guard result[index].startRange < result[index].endRange else {
                throw SettingsDecodingError.invalidRange
            }
            result[index].hourlyRate = max(0, result[index].hourlyRate)
            result[index].monthlySalary = max(0, result[index].monthlySalary)
            result[index].vacationBonusRate = result[index].vacationBonusRate.clamped(to: 0...1)
            result[index].taxRate = result[index].taxRate.clamped(to: 0...1)
            result[index].municipalTaxRate = result[index].municipalTaxRate.clamped(to: 0...1)
            result[index].obWindows = result[index].obWindows.sanitized()
            result[index].recalculateRates()
        }

        for index in result.indices.dropLast() {
            guard result[index].startRange < result[index + 1].startRange else {
                throw SettingsDecodingError.invalidRange
            }
            result[index].endRange = result[index + 1].startRange
        }
        return result
    }
    
    
    private static var fallbackStart: Date {
        SwedishMarket.calendar.date(from: DateComponents(year: 1990, month: 1, day: 1)) ?? Date.distantPast
    }
    private static var fallbackEnd: Date {
        SwedishMarket.calendar.date(from: DateComponents(year: 2100, month: 1, day: 1)) ?? Date.distantFuture
    }
    
    static func makeDefault() -> PaySettings {
        PaySettings(startRange: fallbackStart, endRange: fallbackEnd)
    }
}

private enum SettingsDecodingError: LocalizedError {
    case emptySettings
    case invalidRange

    var errorDescription: String? {
        switch self {
        case .emptySettings:
            String(localized: "Inga löneinställningar fanns sparade.")
        case .invalidRange:
            String(localized: "De sparade löneperioderna innehåller ett ogiltigt datumintervall.")
        }
    }
}
