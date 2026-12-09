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
            revision &+= 1
            save()
            changeHandler?()
        }
    }
    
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

    private let defaults: UserDefaults
    private let store: PaySettingsStoring
    static let legacySettingsKey = "PaySettings"
    static let unreadableBackupKey = "PaySettings.unreadableBackup"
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
            // People who set up pay before first-run setup existed skip it.
            if !hasCompletedOnboarding && hasConfiguredPay {
                hasCompletedOnboarding = true
            }
        }

        do {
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
        settings.contains { $0.hourlyRate > 0 }
    }
    
    func paySettings(for date: Date) -> PaySettings? {
        settings.first { $0.startRange <= date && date < $0.endRange }
    }

    func setChangeHandler(_ handler: @escaping () -> Void) {
        changeHandler = handler
    }

    @discardableResult
    func createPayPeriod(referenceDate: Date = .now, calendar: Calendar = SwedishMarket.calendar) -> UUID? {
        let latestStart = settings.map(\.startRange).max() ?? referenceDate
        let anchorDate = max(referenceDate, latestStart)
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: anchorDate),
              let proposedStart = calendar.date(
                from: calendar.dateComponents([.year, .month], from: nextMonth)
              ) else {
            periodErrorMessage = String(localized: "Startdatum för den nya löneperioden kunde inte skapas.")
            return nil
        }

        let start = calendar.startOfDay(for: proposedStart)
        var updated = settings.sorted { $0.startRange < $1.startRange }

        guard !updated.contains(where: { $0.startRange == start }) else {
            periodErrorMessage = String(localized: "En löneperiod börjar redan på det datumet.")
            return nil
        }

        guard let sourceIndex = updated.firstIndex(where: {
            $0.startRange < start && start < $0.endRange
        }) else {
            periodErrorMessage = String(localized: "Den nya löneperioden måste börja inom en befintlig löneperiod.")
            return nil
        }

        let source = updated[sourceIndex]
        updated[sourceIndex].endRange = start

        // The new period starts as a copy of the one it splits.
        var newSetting = source
        newSetting.id = UUID()
        newSetting.startRange = start
        newSetting.endRange = source.endRange
        newSetting.recalculateRates()
        updated.insert(newSetting, at: sourceIndex + 1)
        settings = updated
        periodErrorMessage = nil
        return newSetting.id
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

    func updateVacationBonusRate(for id: UUID, to rate: Decimal) {
        updateRate(\.vacationBonusRate, for: id, to: rate)
    }

    func updateTaxRate(for id: UUID, to rate: Decimal) {
        updateRate(\.taxRate, for: id, to: rate)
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

    func updateExpectedMonthlyHours(for id: UUID, to hours: Decimal) {
        updateSetting(for: id) { $0.expectedMonthlyHours = hours.clamped(to: 0...400) }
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

    func updateEndDate(for id: UUID, to date: Date, calendar: Calendar = SwedishMarket.calendar) {
        var updated = settings.sorted { $0.startRange < $1.startRange }
        let end = calendar.startOfDay(for: date)
        guard let index = updated.firstIndex(where: { $0.id == id }),
              updated[index].startRange < end else {
            periodErrorMessage = String(localized: "Slutdatum måste vara efter startdatum.")
            return
        }

        if updated.indices.contains(index + 1) {
            guard end < updated[index + 1].endRange else {
                periodErrorMessage = String(localized: "Slutdatumet överlappar nästa löneperiod.")
                return
            }
            updated[index + 1].startRange = end
        }
        updated[index].endRange = end
        settings = updated
        periodErrorMessage = nil
    }
    
    func save() {
        do {
            try store.save(settings)
            persistenceError = nil
        } catch {
            persistenceError = String(localized: "Dina löneinställningar kunde inte sparas: \(error.localizedDescription)")
        }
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
            result[index].vacationBonusRate = result[index].vacationBonusRate.clamped(to: 0...1)
            result[index].taxRate = result[index].taxRate.clamped(to: 0...1)
            result[index].municipalTaxRate = result[index].municipalTaxRate.clamped(to: 0...1)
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
