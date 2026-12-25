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
        #expect(SwedishIncomeTax.hasRules(for: 2027))
        #expect(!SwedishIncomeTax.hasRules(for: 2028))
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

    // MARK: - Monthly salary

    @Test func monthlySalaryIsEarnedOverTheMonthsHours() {
        var settings = PaySettings(
            payType: .monthly,
            monthlySalary: 33_000,
            taxMode: .flat,
            taxRate: .exact("0.30"),
            expectedMonthlyHours: 165,
            startRange: .distantPast,
            endRange: .distantFuture
        )
        settings.recalculateRates()

        #expect(settings.baseHourlyRate == 200)
        // OB comes from the salary itself, not from hourly pay times 160.
        #expect(settings.grossRate(for: .evening) == 255)
        #expect(settings.grossRate(for: .night) == Decimal(200) + .exact("82.5"))
        // No holiday pay on top of a monthly salary.
        #expect(settings.rateBreakdown(for: .day).vacationPay == 0)
        #expect(settings.dayRate == 140)

        settings.taxMode = .table
        settings.recalculateRates(incomeYear: 2026)
        #expect(settings.withholdingRate == SwedishIncomeTax.withholdingRate(
            monthlyTaxableIncome: 33_000,
            incomeYear: 2026,
            municipalTaxRate: PaySettings.defaultMunicipalTaxRate
        ))
    }

    @Test func switchingPayTypeStartsFromTheCurrentPayAndKeepsBothAmounts() throws {
        let viewModel = SettingsViewModel(defaults: makeDefaults())
        let id = try #require(viewModel.settings.first?.id)
        viewModel.updateHourlyRate(for: id, to: 150)

        viewModel.updatePayType(for: id, to: .monthly)
        #expect(viewModel.settings.first?.monthlySalary == 24_000)
        #expect(viewModel.settings.first?.grossRate(for: .day) == 150)

        viewModel.updateMonthlySalary(for: id, to: 32_000)
        #expect(viewModel.settings.first?.grossRate(for: .day) == 200)
        viewModel.updatePayType(for: id, to: .hourly)
        #expect(viewModel.settings.first?.grossRate(for: .day) == 150)
        viewModel.updatePayType(for: id, to: .monthly)
        #expect(viewModel.settings.first?.monthlySalary == 32_000)
    }

    @Test func aMonthlySalaryWithoutHoursGivesNoPay() {
        var settings = PaySettings(
            payType: .monthly, monthlySalary: 30_000, expectedMonthlyHours: 0,
            startRange: .distantPast, endRange: .distantFuture
        )
        settings.recalculateRates()
        #expect(settings.dayRate == 0)
        #expect(settings.grossRate(for: .night) == 0)
    }

    @Test func hoursSavedByOlderVersionsBecomeAnEmploymentRate() {
        func rate(_ type: PayType, _ hours: Decimal) -> Decimal {
            PaySettings.employmentRate(payType: type, monthlyHours: hours)
        }
        #expect(rate(.monthly, 160) == 1)
        #expect(rate(.monthly, 165) == 1)
        #expect(rate(.monthly, 80) == .exact("0.5"))
        #expect(rate(.monthly, 0) == 1)
        #expect(rate(.hourly, 80) == 1)
    }

    @Test func shortAndLongMonthsBothAddUpToTheSalary() throws {
        let calculator = EarningsCalculator(holidayService: HolidayService())
        let calendar = SwedishMarket.calendar
        let viewModel = SettingsViewModel(defaults: makeDefaults())
        let id = try #require(viewModel.settings.first?.id)
        viewModel.updatePayType(for: id, to: .monthly)
        viewModel.updateMonthlySalary(for: id, to: 33_440)
        viewModel.updateHours(in: WorkMonth(year: 2026, month: 2), to: 152)
        viewModel.updateHours(in: WorkMonth(year: 2026, month: 3), to: 176)

        func rate(_ month: Int, _ type: ShiftType = .day) throws -> Decimal {
            let date = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: 10, hour: 10)))
            return try #require(viewModel.paySettings(for: date)).grossRate(for: type)
        }
        #expect(try rate(2) * 152 == 33_440)
        #expect(try rate(3) * 176 == 33_440)
        #expect(try rate(4) * 160 == 33_440)
        // OB follows the salary, not the month's hours.
        #expect(abs((try rate(2, .night) - rate(2) - (rate(3, .night) - rate(3))).doubleValue) < 0.0001)

        // A shift across the month change uses each month's own hours.
        let midnight = WorkMonth(year: 2026, month: 3).start
        let shift = Shift(start: midnight.addingTimeInterval(-3600), end: midnight.addingTimeInterval(3600))
        let gross = calculator.breakdownForFullShift(shift, calendar: calendar) { viewModel.paySettings(for: $0) }.grossPay
        // 28 February and 1 March 2026 are a weekend.
        let weekendOB = Decimal(33_440) / 300
        #expect(abs((gross - (220 + 190 + 2 * weekendOB)).doubleValue) < 0.0001)

        // Clearing a month goes back to the usual hours straight away.
        viewModel.updateHours(in: WorkMonth(year: 2026, month: 2), to: nil)
        #expect(try rate(2) == 209)
    }

    @Test func monthHoursSurvivePayPeriodChanges() throws {
        let viewModel = SettingsViewModel(defaults: makeDefaults())
        let june = WorkMonth(year: 2026, month: 6)
        viewModel.updateHours(in: june, to: 140)
        let id = try #require(viewModel.settings.first?.id)
        viewModel.updatePayType(for: id, to: .monthly)
        viewModel.updateMonthlySalary(for: id, to: 30_000)
        let newID = try #require(viewModel.createPayPeriod())
        viewModel.deletePayPeriod(id: newID)
        #expect(viewModel.paySettings(for: june.start)?.expectedMonthlyHours == 140)
        #expect(viewModel.settings.first?.expectedMonthlyHours == 160)
    }

    // MARK: - OB hours

    @Test func standardOBHoursCoverTheWeek() {
        let windows = OBWindows.standard
        #expect(windows.timeRange(for: .day) == "08:00-18:00")
        #expect(windows.timeRange(for: .evening) == "18:00-24:00")
        #expect(windows.timeRange(for: .night) == "00:00-08:00")
        let day = OBWindows.minutesPerDay
        #expect(windows.shiftType(minuteOfWeek: 7 * 60 + 59) == .night)
        #expect(windows.shiftType(minuteOfWeek: 8 * 60) == .day)
        #expect(windows.shiftType(minuteOfWeek: 5 * day - 1) == .evening)
        #expect(windows.shiftType(minuteOfWeek: 5 * day) == .weekend)
        #expect(windows.shiftType(minuteOfWeek: 7 * day - 1) == .weekend)
        #expect(windows.shiftType(minuteOfWeek: 0) == .night)
    }

    @Test func shownOBHoursMatchTheTypesUsedForPay() {
        // Any order of start times, including equal ones, must show the same
        // hours that are paid.
        let starts = [0, 360, 1095, 1320]
        for day in starts {
            for evening in starts {
                for night in starts {
                    let windows = OBWindows(dayStart: day, eveningStart: evening, nightStart: night)
                    var minutesByType: [ShiftType: Int] = [:]
                    for minute in 0..<OBWindows.minutesPerDay {
                        minutesByType[windows.shiftType(minuteOfWeek: minute), default: 0] += 1
                    }
                    for type in [ShiftType.day, .evening, .night] {
                        guard let window = windows.weekdayWindow(for: type) else {
                            #expect(minutesByType[type] == nil)
                            continue
                        }
                        let length = window.end > window.start
                            ? window.end - window.start
                            : window.end - window.start + OBWindows.minutesPerDay
                        #expect(minutesByType[type] == length, "\(windows) \(type)")
                        #expect(windows.shiftType(minuteOfWeek: window.start) == type)
                    }
                }
            }
        }
    }

    @Test func changingOBHoursUpdatesPayHoursAndShiftType() throws {
        let holidays = HolidayService()
        let calculator = EarningsCalculator(holidayService: holidays)
        let viewModel = SettingsViewModel(defaults: makeDefaults())
        let id = try #require(viewModel.settings.first?.id)
        viewModel.updateHourlyRate(for: id, to: 150)
        let calendar = SwedishMarket.calendar
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 16)))
        let shift = Shift(start: start, end: start.addingTimeInterval(2 * 3600))
        func gross() -> Decimal {
            calculator.breakdownForFullShift(shift, calendar: calendar) { viewModel.paySettings(for: $0) }.grossPay
        }
        #expect(gross() == 300)

        viewModel.updateOBWindows(for: id) { $0.eveningStart = 16 * 60 }

        #expect(gross() == 380)
        #expect(calculator.currentType(for: start, calendar: calendar) { viewModel.paySettings(for: $0) } == .evening)
        #expect(Shift.calculateDominantType(start: shift.start, end: shift.end, holidayService: holidays) {
            viewModel.paySettings(for: $0)?.obWindows ?? .standard
        } == .evening)
    }

    @Test func olderSettingsWithoutOBHoursUseTheStandardOnes() throws {
        #expect(try decodeLegacy(taxRate: "0.3").obWindows == .standard)
    }

    @Test func outOfRangeOBHoursAreClamped() {
        let windows = OBWindows(dayStart: -1, eveningStart: 5000, nightStart: 60, weekendStart: 0, weekendEnd: 99_999)
            .sanitized()
        #expect(windows == OBWindows(dayStart: 0, eveningStart: 1439, nightStart: 60, weekendStart: 5760, weekendEnd: 11_519))
    }

    // MARK: - Storage

    @Test func payPeriodsPersistInSwiftData() throws {
        let container = try ModelContainer(
            for: Shift.self, PayPeriodRecord.self, MonthHoursRecord.self, TaxAdjustmentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let store = SwiftDataPaySettingsStore(modelContext: container.mainContext)
        let first = SettingsViewModel(defaults: makeDefaults(), store: store)
        let id = try #require(first.settings.first?.id)
        first.updateHourlyRate(for: id, to: 190)
        first.updateTaxMode(for: id, to: .flat)
        first.updateOBProfile(for: id, to: .custom)
        first.updateCustomOB(for: id, type: .weekend, to: 42)
        let windows = OBWindows(dayStart: 360, eveningStart: 1140, nightStart: 1320, weekendStart: 6900, weekendEnd: 10_500)
        first.updateOBWindows(for: id) { $0 = windows }
        first.updatePayType(for: id, to: .monthly)
        first.updateMonthlySalary(for: id, to: 31_500)
        first.updateEmploymentRate(for: id, to: .exact("0.75"))
        first.updateHours(in: WorkMonth(year: 2026, month: 6), to: 152)
        first.updateHours(in: WorkMonth(year: 2026, month: 7), to: 176)
        first.updateHours(in: WorkMonth(year: 2026, month: 7), to: nil)
        first.setTaxAdjustment(rate: .exact("0.2"), from: WorkMonth(year: 2026, month: 2))
        first.setTaxAdjustment(rate: .exact("0.12"), from: WorkMonth(year: 2026, month: 3), replacing: WorkMonth(year: 2026, month: 2))

        let reloaded = SettingsViewModel(defaults: makeDefaults(), store: store)
        let setting = try #require(reloaded.settings.first)
        #expect(reloaded.settings.count == 1)
        #expect(setting.hourlyRate == 190)
        #expect(setting.taxMode == .flat)
        #expect(setting.customOB.weekend == 42)
        #expect(setting.obWindows == windows)
        #expect(setting.payType == .monthly)
        #expect(setting.monthlySalary == 31_500)
        #expect(setting.employmentRate == .exact("0.75"))
        #expect(reloaded.monthHours == [WorkMonth(year: 2026, month: 6): 152])
        #expect(reloaded.taxAdjustments.map(\.firstMonth) == [WorkMonth(year: 2026, month: 3)])
        #expect(reloaded.taxAdjustments.first?.rate == .exact("0.12"))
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
