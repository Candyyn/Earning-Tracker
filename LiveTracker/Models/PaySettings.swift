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
        func round(_ value: Decimal) -> Decimal {
            var input = value
            var result = Decimal()
            NSDecimalRound(&result, &input, 2, .plain)
            return result
        }
        return Self(
            evening: round(evening),
            night: round(night),
            weekend: round(weekend),
            holiday: round(holiday),
            holidayMajor: round(holidayMajor)
        )
    }
}

struct PaySettings: Identifiable, Codable, Equatable {
    var id = UUID()
    
    var hourlyRate: Decimal = 0
    var vacationBonusRate: Decimal = Self.defaultVacationBonusRate
    var taxMode: TaxMode = .table
    /// Used when `taxMode` is `.flat`.
    var taxRate: Decimal = Self.defaultTaxRate
    /// Municipal plus regional rate from the tax decision, used by `.table`.
    var municipalTaxRate: Decimal = Self.defaultMunicipalTaxRate
    /// Typical hours per month; sets the income level the tax table applies.
    var expectedMonthlyHours: Decimal = Self.standardHoursPerMonth
    var obProfile: OBProfile = .monthlySalaryDivisors
    var customOB = OBSupplements()
    
    var dayRate: Decimal = 0     // 08:00-18:00
    var eveningRate: Decimal = 0 // 18:00-24:00
    var nightRate: Decimal = 0   // 00:00-08:00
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

    /// Supplements from the monthly-salary formula for the current hourly rate.
    var standardOB: OBSupplements {
        let monthlySalary = hourlyRate * Self.standardHoursPerMonth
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
        guard hourlyRate > 0 else {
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
        case .table:
            let monthlyTaxable = hourlyRate * (1 + vacationBonusRate) * expectedMonthlyHours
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
        let vacationPay = grossRate * vacationBonusRate
        let netPay = netRate(for: type)

        return PayRateBreakdown(
            grossPay: grossRate,
            vacationPay: vacationPay,
            estimatedWithheldTax: max(0, grossRate + vacationPay - netPay),
            netPay: netPay
        )
    }

    func grossRate(for type: ShiftType) -> Decimal {
        guard hourlyRate > 0 else { return 0 }
        return hourlyRate + activeOB[type]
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
        let taxable = grossRate * (1 + vacationBonusRate)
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
        obProfile = try container.decodeIfPresent(OBProfile.self, forKey: .obProfile) ?? .monthlySalaryDivisors
        customOB = try container.decodeIfPresent(OBSupplements.self, forKey: .customOB) ?? OBSupplements()
        startRange = try container.decode(Date.self, forKey: .startRange)
        endRange = try container.decode(Date.self, forKey: .endRange)
        recalculateRates()
    }
}
