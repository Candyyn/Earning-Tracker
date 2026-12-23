//
//  PaySettings.swift
//  Tracker
//
//  Created by Emil Magnusson on 2025-08-11.
//

import Foundation

struct PayRateBreakdown: Equatable, Sendable {
    let grossPay: Decimal
    let vacationPay: Decimal
    let estimatedWithheldTax: Decimal
    let netPay: Decimal

    var taxableGross: Decimal { grossPay + vacationPay }
}

/// How the base pay is set.
nonisolated enum PayType: String, Codable, CaseIterable, Sendable {
    case hourly
    /// A fixed monthly salary, earned over the month's planned hours; see
    /// `SalaryMonthPart`.
    case monthly
}

/// How preliminary tax is withheld from pay.
nonisolated enum TaxMode: String, Codable, CaseIterable, Sendable {
    /// Skatteverket's tables (column 1) for the user's municipal tax rate,
    /// as for a main employer.
    case table
    /// A fixed percentage, e.g. 30 % on a secondary job (sidoinkomst) or
    /// after an adjustment decision (jämkning).
    case flat
}

/// Where the unsocial-hours supplements (OB) come from.
nonisolated enum OBProfile: String, Codable, CaseIterable, Sendable {
    /// Monthly salary (hourly × 160) divided by 600 / 400 / 300 / 300 / 150,
    /// as in the municipal and regional agreements.
    case monthlySalaryDivisors
    /// Kronor per hour entered from the user's own agreement or payslip.
    case custom
}

/// OB supplements in kronor per hour, before vacation pay and tax.
nonisolated struct OBSupplements: Codable, Equatable, Sendable {
    var evening: Decimal = 0
    var night: Decimal = 0
    var weekend: Decimal = 0
    var holiday: Decimal = 0
    var holidayMajor: Decimal = 0

    subscript(type: ShiftType) -> Decimal {
        get {
            switch type {
            case .day: 0
            case .evening: evening
            case .night: night
            case .weekend: weekend
            case .holiday: holiday
            case .holidayMajor: holidayMajor
            }
        }
        set {
            switch type {
            case .day: break
            case .evening: evening = newValue
            case .night: night = newValue
            case .weekend: weekend = newValue
            case .holiday: holiday = newValue
            case .holidayMajor: holidayMajor = newValue
            }
        }
    }
}

extension OBSupplements {
    /// Amounts rounded to whole öre, for showing and editing.
    func rounded() -> Self {
        Self(
            evening: evening.roundedToOre(),
            night: night.roundedToOre(),
            weekend: weekend.roundedToOre(),
            holiday: holiday.roundedToOre(),
            holidayMajor: holidayMajor.roundedToOre()
        )
    }
}

struct PaySettings: Identifiable, Codable, Equatable {
    var id = UUID()
    
    var payType: PayType = .hourly
    /// Used when `payType` is `.hourly`; see `baseHourlyRate`.
    var hourlyRate: Decimal = 0
    /// Gross salary per month, used when `payType` is `.monthly`.
    var monthlySalary: Decimal = 0
    var vacationBonusRate: Decimal = Self.defaultVacationBonusRate
    var taxMode: TaxMode = .table
    /// Used when `taxMode` is `.flat`.
    var taxRate: Decimal = Self.defaultTaxRate
    /// Set for a month with a tax decision (jämkning), which goes before the
    /// tax table. Not stored with the period.
    var adjustedTaxRate: Decimal?
    /// Municipal plus regional rate from the tax decision, used by `.table`.
    var municipalTaxRate: Decimal = Self.defaultMunicipalTaxRate
    /// Typical hours per month; sets the income level the tax table applies,
    /// and what an hour is worth with a monthly salary.
    var expectedMonthlyHours: Decimal = Self.standardHoursPerMonth
    /// Share of full time, used with `.monthly` when a month's schedule is not
    /// complete.
    var employmentRate: Decimal = 1
    var obProfile: OBProfile = .monthlySalaryDivisors
    var customOB = OBSupplements()
    var obWindows = OBWindows()
    
    var dayRate: Decimal = 0
    var eveningRate: Decimal = 0
    var nightRate: Decimal = 0
    var weekendRate: Decimal = 0
    var holidayRateA: Decimal = 0
    var holidayRateB: Decimal = 0
    /// Share withheld as preliminary tax, worked out by `recalculateRates()`.
    private(set) var withholdingRate: Decimal = 0
    
    var startRange: Date
    var endRange: Date
    
    static let defaultVacationBonusRate: Decimal = .exact("0.125")
    static let defaultTaxRate: Decimal = .exact("0.30")
    /// Roughly the national average total municipal tax for 2026.
    static let defaultMunicipalTaxRate: Decimal = .exact("0.3241")
    static let standardHoursPerMonth: Decimal = 160 // 8 * 5 * 4
    
    // MARK: - OB Constants
    private static let eveningOBDivisor: Decimal = 600
    private static let nightOBDivisor: Decimal = 400
    private static let weekendOBDivisor: Decimal = 300
    private static let holidayAOBDivisor: Decimal = 300
    private static let holidayBOBDivisor: Decimal = 150

    /// Gross pay for one ordinary hour, whatever the pay type.
    var baseHourlyRate: Decimal {
        switch payType {
        case .hourly: hourlyRate
        case .monthly: expectedMonthlyHours > 0 ? monthlySalary / expectedMonthlyHours : 0
        }
    }

    /// These settings with the identity and dates of another period.
    func withDates(of other: PaySettings) -> PaySettings {
        var result = self
        result.id = other.id
        result.startRange = other.startRange
        result.endRange = other.endRange
        return result
    }

    /// Compares what the user can set, not the rates worked out from it.
    func hasSamePay(as other: PaySettings) -> Bool {
        var lhs = withDates(of: other)
        var rhs = other
        lhs.recalculateRates()
        rhs.recalculateRates()
        return lhs == rhs
    }

    /// The first and last periods are stored with far-off dates.
    var hasOpenStart: Bool { SwedishMarket.calendar.component(.year, from: startRange) <= 1990 }
    var hasOpenEnd: Bool { SwedishMarket.calendar.component(.year, from: endRange) >= 2100 }

    /// Whether the user has entered a wage or salary.
    var hasPay: Bool {
        (payType == .monthly ? monthlySalary : hourlyRate) > 0
    }

    /// The share of full time for periods saved before it could be set, when
    /// part-timers with a salary entered fewer hours per month instead.
    static func employmentRate(payType: PayType, monthlyHours: Decimal) -> Decimal {
        guard payType == .monthly, monthlyHours > 0, monthlyHours < 150 else { return 1 }
        let steps = (monthlyHours / standardHoursPerMonth * 20).doubleValue.rounded()
        return max(minimumEmploymentRate, Decimal(steps) / 20)
    }
    static let minimumEmploymentRate: Decimal = .exact("0.05")

    /// Holiday pay on top of each hour. A monthly salary is paid during
    /// holidays instead, so nothing is added to it.
    var addedVacationRate: Decimal {
        payType == .monthly ? 0 : vacationBonusRate
    }

    /// Changes the pay type, starting from the equivalent of the current pay
    /// when the new type has no amount yet.
    mutating func switchPayType(to type: PayType) {
        guard type != payType else { return }
        let currentHourly = baseHourlyRate
        switch type {
        case .hourly:
            if hourlyRate == 0 { hourlyRate = currentHourly.roundedToOre() }
        case .monthly:
            if monthlySalary == 0 { monthlySalary = (currentHourly * expectedMonthlyHours).roundedToOre() }
        }
        payType = type
    }

    /// Supplements from the monthly-salary formula, using the actual salary
    /// when there is one.
    var standardOB: OBSupplements {
        let monthlySalary = payType == .monthly ? monthlySalary : hourlyRate * Self.standardHoursPerMonth
        return OBSupplements(
            evening: monthlySalary / Self.eveningOBDivisor,
            night: monthlySalary / Self.nightOBDivisor,
            weekend: monthlySalary / Self.weekendOBDivisor,
            holiday: monthlySalary / Self.holidayAOBDivisor,
            holidayMajor: monthlySalary / Self.holidayBOBDivisor
        )
    }

    var activeOB: OBSupplements {
        switch obProfile {
        case .monthlySalaryDivisors: standardOB
        case .custom: customOB
        }
    }
    
    mutating func recalculateRates(incomeYear: Int = SwedishMarket.calendar.component(.year, from: .now)) {
        guard baseHourlyRate > 0 else {
            dayRate = 0
            eveningRate = 0
            nightRate = 0
            weekendRate = 0
            holidayRateA = 0
            holidayRateB = 0
            withholdingRate = 0
            return
        }

        switch taxMode {
        case .flat:
            withholdingRate = taxRate
        case .table where adjustedTaxRate != nil:
            withholdingRate = adjustedTaxRate ?? 0
        case .table:
            let monthlyTaxable = payType == .monthly
                ? monthlySalary
                : hourlyRate * (1 + addedVacationRate) * expectedMonthlyHours
            withholdingRate = SwedishIncomeTax.withholdingRate(
                monthlyTaxableIncome: monthlyTaxable,
                incomeYear: incomeYear,
                municipalTaxRate: municipalTaxRate
            )
        }

        dayRate = netForOneHour(grossRate: grossRate(for: .day))
        eveningRate = netForOneHour(grossRate: grossRate(for: .evening))
        nightRate = netForOneHour(grossRate: grossRate(for: .night))
        weekendRate = netForOneHour(grossRate: grossRate(for: .weekend))
        holidayRateA = netForOneHour(grossRate: grossRate(for: .holiday))
        holidayRateB = netForOneHour(grossRate: grossRate(for: .holidayMajor))
    }

    func rateBreakdown(for type: ShiftType) -> PayRateBreakdown {
        let grossRate = grossRate(for: type)
        let vacationPay = grossRate * addedVacationRate
        let netPay = netRate(for: type)

        return PayRateBreakdown(
            grossPay: grossRate,
            vacationPay: vacationPay,
            estimatedWithheldTax: max(0, grossRate + vacationPay - netPay),
            netPay: netPay
        )
    }

    func grossRate(for type: ShiftType) -> Decimal {
        guard baseHourlyRate > 0 else { return 0 }
        return baseHourlyRate + activeOB[type]
    }

    func netRate(for type: ShiftType) -> Decimal {
        switch type {
        case .day: dayRate
        case .evening: eveningRate
        case .night: nightRate
        case .weekend: weekendRate
        case .holiday: holidayRateA
        case .holidayMajor: holidayRateB
        }
    }
    
    private func netForOneHour(grossRate: Decimal) -> Decimal {
        let taxable = grossRate * (1 + addedVacationRate)
        return taxable - taxable * withholdingRate
    }
}

// Custom decoding lives in an extension so the memberwise initializer is kept.
// Older stored settings predate the per-period tax, vacation and OB settings.
extension PaySettings {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        hourlyRate = try container.decodeIfPresent(Decimal.self, forKey: .hourlyRate) ?? 0
        payType = try container.decodeIfPresent(PayType.self, forKey: .payType) ?? .hourly
        monthlySalary = try container.decodeIfPresent(Decimal.self, forKey: .monthlySalary) ?? 0
        vacationBonusRate = try container.decodeIfPresent(Decimal.self, forKey: .vacationBonusRate)
            ?? Self.defaultVacationBonusRate
        let storedTaxRate = try container.decodeIfPresent(Decimal.self, forKey: .taxRate)
        taxRate = storedTaxRate ?? Self.defaultTaxRate
        // Settings saved before tax tables existed used a flat rate. Keep a
        // rate the user changed; the untouched 30 % default moves to tables.
        taxMode = try container.decodeIfPresent(TaxMode.self, forKey: .taxMode)
            ?? (storedTaxRate.map { abs($0 - Self.defaultTaxRate) > .exact("0.0001") } == true ? .flat : .table)
        municipalTaxRate = try container.decodeIfPresent(Decimal.self, forKey: .municipalTaxRate)
            ?? Self.defaultMunicipalTaxRate
        expectedMonthlyHours = try container.decodeIfPresent(Decimal.self, forKey: .expectedMonthlyHours)
            ?? Self.standardHoursPerMonth
        employmentRate = try container.decodeIfPresent(Decimal.self, forKey: .employmentRate)
            ?? Self.employmentRate(payType: payType, monthlyHours: expectedMonthlyHours)
        obProfile = try container.decodeIfPresent(OBProfile.self, forKey: .obProfile) ?? .monthlySalaryDivisors
        customOB = try container.decodeIfPresent(OBSupplements.self, forKey: .customOB) ?? OBSupplements()
        obWindows = try container.decodeIfPresent(OBWindows.self, forKey: .obWindows) ?? .standard
        startRange = try container.decode(Date.self, forKey: .startRange)
        endRange = try container.decode(Date.self, forKey: .endRange)
        recalculateRates()
    }
}
