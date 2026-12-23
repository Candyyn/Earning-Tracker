import Foundation
import Testing
@testable import LiveTracker

/// Runs the pay cases in `shared/pay-calculation-cases.json`. The Android app
/// runs the same file, so both apps must produce the same amounts.
@MainActor
struct SharedPayCasesTests {
    private struct Fixture: Decodable {
        let settings: Settings
        let cases: [Case]

        struct Settings: Decodable {
            let vacationRate: String
            let flatTaxRate: String
        }

        struct Case: Decodable {
            let name: String
            let payPeriods: [Period]
            let shift: ShiftData
            let expected: Expected
        }

        struct Period: Decodable {
            let hourlyRate: String
            let obWindows: OBWindows?
            let start: String
            let end: String
        }

        struct ShiftData: Decodable {
            let start: String
            let end: String
            let breakStart: String?
            let breakEnd: String?
            let breakPaid: Bool?
        }

        struct Expected: Decodable {
            let grossPay: String
            let vacationPay: String
            let netPay: String
        }
    }

    private static let fixtureURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("shared/pay-calculation-cases.json")

    @Test func sharedCasesMatch() throws {
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: Self.fixtureURL))
        #expect(fixture.cases.count >= 10)
        let calculator = EarningsCalculator(holidayService: HolidayService())

        for testCase in fixture.cases {
            let periods = try testCase.payPeriods.map { period in
                var settings = PaySettings(
                    hourlyRate: .exact(period.hourlyRate),
                    vacationBonusRate: .exact(fixture.settings.vacationRate),
                    taxMode: .flat,
                    taxRate: .exact(fixture.settings.flatTaxRate),
                    obWindows: period.obWindows ?? .standard,
                    startRange: try date(period.start),
                    endRange: try date(period.end)
                )
                settings.recalculateRates()
                return settings
            }
            let shift = Shift(
                start: try date(testCase.shift.start),
                end: try date(testCase.shift.end),
                breakStart: try testCase.shift.breakStart.map(date),
                breakEnd: try testCase.shift.breakEnd.map(date),
                breakPaid: testCase.shift.breakPaid ?? false
            )
            let breakdown = calculator.breakdownForFullShift(
                shift,
                calendar: SwedishMarket.calendar
            ) { date in
                periods.first { $0.startRange <= date && date < $0.endRange }
            }

            expectClose(breakdown.grossPay, testCase.expected.grossPay, testCase.name, "gross")
            expectClose(breakdown.vacationPay, testCase.expected.vacationPay, testCase.name, "vacation")
            expectClose(breakdown.netPay, testCase.expected.netPay, testCase.name, "net")
        }
    }

    private func expectClose(_ actual: Decimal, _ expected: String, _ name: String, _ field: String) {
        let difference = abs((actual - .exact(expected)).doubleValue)
        #expect(difference <= 0.01, "\(name): \(field) was \(actual), expected \(expected)")
    }

    private func date(_ value: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = SwedishMarket.timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return try #require(formatter.date(from: value))
    }
}
