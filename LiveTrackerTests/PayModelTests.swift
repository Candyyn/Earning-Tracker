import Foundation
import SwiftData
import Testing
@testable import LiveTracker

@MainActor
struct PayModelTests {
    // MARK: - Constants and tax

    @Test func payDefaultsAreExactDecimals() {
        #expect(PaySettings.defaultVacationBonusRate == Decimal(string: "0.125"))
        #expect(PaySettings.defaultTaxRate == Decimal(string: "0.3"))
        #expect(PaySettings.defaultMunicipalTaxRate == Decimal(string: "0.3241"))
    }

    @Test func taxTableWithholdingMatchesTheAnnualTaxModel() {
        var settings = PaySettings(hourlyRate: 180, startRange: .distantPast, endRange: .distantFuture)
        settings.recalculateRates(incomeYear: 2026)

        let monthly = Decimal(180) * Decimal(string: "1.125")! * 160
        let annualTax = SwedishIncomeTax.annualTax(
            grossEmploymentIncome: monthly * 12,
            incomeYear: 2026,
            municipalTaxRate: PaySettings.defaultMunicipalTaxRate
        )
        #expect(settings.taxMode == .table)
        #expect(settings.withholdingRate == annualTax / (monthly * 12))
        #expect(settings.withholdingRate > Decimal(string: "0.15")!)
        #expect(settings.withholdingRate < Decimal(string: "0.30")!)
        let expectedDayRate = monthly / 160 * (1 - settings.withholdingRate)
        #expect(abs((settings.dayRate - expectedDayRate).doubleValue) < 0.0001)
    }

    @Test func fewerHoursMeanALowerTaxTableLevel() {
        var fullTime = PaySettings(hourlyRate: 180, startRange: .distantPast, endRange: .distantFuture)
        fullTime.recalculateRates(incomeYear: 2026)
        var partTime = fullTime
        partTime.expectedMonthlyHours = 40
        partTime.recalculateRates(incomeYear: 2026)

        #expect(partTime.withholdingRate < fullTime.withholdingRate)
        #expect(partTime.dayRate > fullTime.dayRate)
    }

    @Test func flatTaxModeUsesTheEnteredRate() {
        var settings = PaySettings(
            hourlyRate: 100,
            taxMode: .flat,
            taxRate: .exact("0.30"),
            startRange: .distantPast,
            endRange: .distantFuture
        )
        settings.recalculateRates()
        #expect(settings.withholdingRate == .exact("0.30"))
        #expect(settings.dayRate == .exact("78.75"))
    }

    @Test func taxRulesAreFlaggedForYearsTheAppDoesNotKnow() {
        #expect(SwedishIncomeTax.hasRules(for: 2025))
        #expect(SwedishIncomeTax.hasRules(for: 2026))
        #expect(!SwedishIncomeTax.hasRules(for: 2027))
        #expect(!SwedishIncomeTax.hasRules(for: 2024))
    }

    // MARK: - Decoding older settings

    @Test func untouchedLegacyTaxRateMovesToTaxTables() throws {
        let decoded = try decodeLegacy(taxRate: "0.3")
        #expect(decoded.taxMode == .table)
        #expect(decoded.obProfile == .monthlySalaryDivisors)
    }

    @Test func customisedLegacyTaxRateStaysFlat() throws {
        let decoded = try decodeLegacy(taxRate: "0.25")
        #expect(decoded.taxMode == .flat)
        #expect(decoded.taxRate == .exact("0.25"))
    }

    private func decodeLegacy(taxRate: String) throws -> PaySettings {
        let json = """
        {"hourlyRate": 150, "taxRate": \(taxRate), "vacationBonusRate": 0.125,
         "startRange": 0, "endRange": 2000000000}
        """
        return try JSONDecoder().decode(PaySettings.self, from: Data(json.utf8))
    }

    // MARK: - OB

    @Test func customOBAmountsReplaceTheFormula() {
        var settings = PaySettings(
            hourlyRate: 150,
            obProfile: .custom,
            customOB: OBSupplements(evening: 25, night: 50, weekend: 60, holiday: 70, holidayMajor: 140),
            startRange: .distantPast,
            endRange: .distantFuture
        )
        settings.recalculateRates()

        #expect(settings.grossRate(for: .day) == 150)
        #expect(settings.grossRate(for: .evening) == 175)
        #expect(settings.grossRate(for: .night) == 200)
        #expect(settings.grossRate(for: .holidayMajor) == 290)
        let expectedEvening = 175 * (1 + settings.vacationBonusRate) * (1 - settings.withholdingRate)
        #expect(abs((settings.eveningRate - expectedEvening).doubleValue) < 0.0001)
    }

    @Test func switchingToCustomOBStartsFromTheFormulaAmounts() throws {
        let viewModel = SettingsViewModel(defaults: makeDefaults())
        let id = try #require(viewModel.settings.first?.id)
        viewModel.updateHourlyRate(for: id, to: 150)
        let before = try #require(viewModel.settings.first)

        viewModel.updateOBProfile(for: id, to: .custom)
        let after = try #require(viewModel.settings.first)

        #expect(after.obProfile == .custom)
        #expect(after.customOB == before.standardOB.rounded())
        #expect(abs((after.eveningRate - before.eveningRate).doubleValue) < 0.01)

        viewModel.updateCustomOB(for: id, type: .night, to: 99)
        #expect(viewModel.settings.first?.grossRate(for: .night) == 249)
    }

    // MARK: - Storage

    @Test func payPeriodsPersistInSwiftData() throws {
        let container = try ModelContainer(
            for: Shift.self, PayPeriodRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let store = SwiftDataPaySettingsStore(modelContext: container.mainContext)
        let first = SettingsViewModel(defaults: makeDefaults(), store: store)
        let id = try #require(first.settings.first?.id)
        first.updateHourlyRate(for: id, to: 190)
        first.updateTaxMode(for: id, to: .flat)
        first.updateOBProfile(for: id, to: .custom)
        first.updateCustomOB(for: id, type: .weekend, to: 42)

        let reloaded = SettingsViewModel(defaults: makeDefaults(), store: store)
        let setting = try #require(reloaded.settings.first)
        #expect(reloaded.settings.count == 1)
        #expect(setting.hourlyRate == 190)
        #expect(setting.taxMode == .flat)
        #expect(setting.customOB.weekend == 42)
        #expect(try container.mainContext.fetchCount(FetchDescriptor<PayPeriodRecord>()) == 1)

        let newID = try #require(reloaded.createPayPeriod())
        #expect(reloaded.persistenceError == nil)
        #expect(reloaded.settings.count == 2)
        let again = SettingsViewModel(defaults: makeDefaults(), store: store)
        #expect(again.settings.map(\.id).contains(newID))
        #expect(try container.mainContext.fetchCount(FetchDescriptor<PayPeriodRecord>()) == 2)
    }

    @Test func legacyUserDefaultsSettingsMoveIntoTheStore() throws {
        let defaults = makeDefaults()
        var legacy = PaySettings(hourlyRate: 210, startRange: .distantPast, endRange: .distantFuture)
        legacy.recalculateRates()
        defaults.set(try JSONEncoder().encode([legacy]), forKey: SettingsViewModel.legacySettingsKey)
        let store = InMemoryPaySettingsStore()

        let viewModel = SettingsViewModel(defaults: defaults, store: store)

        #expect(viewModel.settings.first?.hourlyRate == 210)
        #expect(store.stored.first?.hourlyRate == 210)
        #expect(defaults.data(forKey: SettingsViewModel.legacySettingsKey) == nil)
        #expect(viewModel.hasCompletedOnboarding)
    }

    @Test func newInstallsStartWithFirstRunSetup() {
        let viewModel = SettingsViewModel(defaults: makeDefaults())
        #expect(!viewModel.hasConfiguredPay)
        #expect(!viewModel.hasCompletedOnboarding)
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "PayModelTests.\(UUID().uuidString)")!
    }
}
