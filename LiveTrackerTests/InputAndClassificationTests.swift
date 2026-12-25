import Foundation
import Testing
@testable import LiveTracker

@MainActor
struct InputAndClassificationTests {
    private let calendar = SwedishMarket.calendar

    // MARK: - Typed amounts

    @Test(arguments: [
        ("185,50", "185.5"), ("185.50", "185.5"), ("185.50 kr", "185.5"),
        ("25 000,50 kr", "25000.5"), ("25\u{00A0}000.50\u{00A0}kr", "25000.5"),
        ("25.000,50", "25000.5"), ("25,000.50", "25000.5"), ("1 000 000", "1000000"),
        ("1.000.000", "1000000"), ("180", "180"), ("180,", "180"),
    ])
    func wageAcceptsEitherDecimalSeparator(text: String, expected: String) throws {
        #expect(try KronorInputStyle().parseStrategy.parse(text) == .exact(expected))
    }

    @Test(arguments: ["", "kr", ","])
    func wageWithoutDigitsIsRejected(text: String) {
        #expect(Decimal(userInput: text) == nil)
    }

    @Test func shownWageReadsBackUnchanged() throws {
        let style = KronorInputStyle()
        let wage = Decimal.exact("25000.5")
        #expect(try style.parseStrategy.parse(style.format(wage)) == wage)
    }

    // MARK: - Dominant type

    @Test func aTieBetweenTypesIsAlwaysResolvedTheSameWay() throws {
        // 14-22 on a Monday is four hours of day and four of evening.
        let type = Shift.calculateDominantType(
            start: try date(15, 14), end: try date(15, 22), holidayService: HolidayService()
        )
        #expect(type == .day)
    }

    @Test func dominantTypeFollowsOBTimesToTheMinute() throws {
        var windows = OBWindows.standard
        windows.eveningStart = 18 * 60 + 10
        // 18:00-18:19 is ten minutes of day and nine of evening.
        let type = Shift.calculateDominantType(
            start: try date(15, 18), end: try date(15, 18, 19), holidayService: HolidayService()
        ) { _ in windows }
        #expect(type == .day)
    }

    // MARK: - Breaks on moved calendar events

    @Test func breakFollowsAnEventMovedToAnotherDay() throws {
        let moved = metadata(try date(15, 12), try date(15, 13)).aligned(
            toShiftFrom: try date(17, 10), to: try date(17, 19), originalStart: try date(15, 8)
        )
        #expect(moved == metadata(try date(17, 14), try date(17, 15)))
    }

    @Test func breakStaysPutWhenItStillFitsOrCannotBePlaced() throws {
        let original = metadata(try date(15, 12), try date(15, 13))
        // Start moved half an hour; the break is still inside.
        #expect(original.aligned(
            toShiftFrom: try date(15, 8, 30), to: try date(15, 17), originalStart: try date(15, 8)
        ) == original)
        // Shortened and moved, so the break no longer fits.
        #expect(original.aligned(
            toShiftFrom: try date(17, 8), to: try date(17, 10), originalStart: try date(15, 8)
        ) == original)
        #expect(original.aligned(
            toShiftFrom: try date(17, 8), to: try date(17, 17), originalStart: nil
        ) == original)
    }

    @Test func theShiftsLinkCanBeKeptInTheNotes() throws {
        let link = ShiftDeepLink(shiftID: UUID(), referenceDate: try date(15, 8))
        let notes = ShiftEventNotes.notes(
            preservingUserTextFrom: "Egen text", breakStart: nil, breakEnd: nil, breakPaid: false, link: link
        )
        #expect(ShiftEventNotes.link(from: notes) == link)
        #expect(ShiftEventNotes.removingMetadata(from: notes).hasPrefix("Egen text"))
        // Without one, the notes look as they did in earlier versions.
        let plain = ShiftEventNotes.notes(
            preservingUserTextFrom: notes, breakStart: nil, breakEnd: nil, breakPaid: false
        )
        #expect(ShiftEventNotes.link(from: plain) == nil)
        #expect(!plain.contains("link"))
    }

    @Test func datesAreShownInSwedishTimeWhateverTheDeviceUses() throws {
        let deviceZone = NSTimeZone.default
        defer { NSTimeZone.default = deviceZone }
        NSTimeZone.default = try #require(TimeZone(identifier: "America/New_York"))

        let format = SwedishMarket.dateFormat(locale: SwedishMarket.locale)
        #expect(try date(15, 8).formatted(format.hour().minute()) == "08:00")
        // Midnight in Sweden is still the previous month in New York.
        #expect(try date(1, 0).formatted(format.month(.wide)) == "juni")
    }

    private func metadata(_ start: Date, _ end: Date) -> ShiftEventNotes.BreakMetadata {
        ShiftEventNotes.BreakMetadata(version: 1, breakStart: start, breakEnd: end, breakPaid: false)
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute)))
    }
}
