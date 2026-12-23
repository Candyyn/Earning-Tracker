import Foundation

/// When each unsocial-hours (OB) rate applies, in Swedish local time.
///
/// Day, evening and night only store when they start: each lasts until the
/// next one begins, so there can be no gaps or overlaps. When two start at the
/// same time the earlier one (in the order day, evening, night, day) is unused.
nonisolated struct OBWindows: Codable, Equatable, Sendable {
    static let minutesPerDay = 24 * 60
    static let minutesPerWeek = 7 * minutesPerDay
    static let standard = OBWindows()

    /// Minutes after midnight on weekdays.
    var dayStart = 8 * 60
    var eveningStart = 18 * 60
    var nightStart = 0

    /// Minutes after Monday 00:00. The weekend starts on Friday or Saturday,
    /// and ends on Sunday or on the Monday after, which is past
    /// `minutesPerWeek`.
    var weekendStart = 5 * minutesPerDay
    var weekendEnd = 7 * minutesPerDay

    static let weekendStartRange = (4 * minutesPerDay)...(6 * minutesPerDay - 1)
    static let weekendEndRange = (6 * minutesPerDay)...(8 * minutesPerDay - 1)

    /// Keeps every value within what the settings allow.
    func sanitized() -> Self {
        func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
            min(range.upperBound, max(range.lowerBound, value))
        }
        let dayRange = 0...(Self.minutesPerDay - 1)
        return Self(
            dayStart: clamp(dayStart, to: dayRange),
            eveningStart: clamp(eveningStart, to: dayRange),
            nightStart: clamp(nightStart, to: dayRange),
            weekendStart: clamp(weekendStart, to: Self.weekendStartRange),
            weekendEnd: clamp(weekendEnd, to: Self.weekendEndRange)
        )
    }

    /// The weekday types in use and when they start.
    private var weekdayStarts: [(type: ShiftType, start: Int)] {
        if dayStart == eveningStart && eveningStart == nightStart {
            return [(.day, dayStart)]
        }
        var starts: [(type: ShiftType, start: Int)] = []
        if dayStart != eveningStart { starts.append((.day, dayStart)) }
        if eveningStart != nightStart { starts.append((.evening, eveningStart)) }
        if nightStart != dayStart { starts.append((.night, nightStart)) }
        return starts
    }

    /// Start and end in minutes after midnight for day, evening or night, or
    /// nil when it is unused. An end at midnight is 24:00; equal values mean
    /// the whole day.
    func weekdayWindow(for type: ShiftType) -> (start: Int, end: Int)? {
        let starts = weekdayStarts
        guard let start = starts.first(where: { $0.type == type })?.start else { return nil }
        let length = starts
            .filter { $0.type != type }
            .map { Self.minutes(from: start, to: $0.start) }
            .min() ?? 0
        let end = (start + length) % Self.minutesPerDay
        return (start, end == 0 && length > 0 ? Self.minutesPerDay : end)
    }

    /// The type for a weekday or weekend, leaving public holidays aside.
    func shiftType(minuteOfWeek: Int) -> ShiftType {
        if (weekendStart..<weekendEnd).contains(minuteOfWeek)
            || minuteOfWeek + Self.minutesPerWeek < weekendEnd {
            return .weekend
        }
        let minute = minuteOfWeek % Self.minutesPerDay
        // The type that started most recently is the one that applies.
        return weekdayStarts
            .min { Self.minutes(from: $0.start, to: minute) < Self.minutes(from: $1.start, to: minute) }?
            .type ?? .day
    }

    @MainActor
    func shiftType(for date: Date, calendar: Calendar, holidays: [HolidayDates]) -> ShiftType {
        if holidays.contains(where: { $0.isTierB(date: date) }) {
            return .holidayMajor
        }
        if holidays.contains(where: { $0.isTierA(date: date) }) {
            return .holiday
        }
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        let daysAfterMonday = ((parts.weekday ?? 2) + 5) % 7
        return shiftType(
            minuteOfWeek: daysAfterMonday * Self.minutesPerDay + (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        )
    }

    /// The next time the type may change.
    func nextBoundary(after date: Date, calendar: Calendar, holidayBoundaries: [Date]) -> Date {
        let minutes = Set(
            [0, dayStart, eveningStart, nightStart, weekendStart, weekendEnd].map { $0 % Self.minutesPerDay }
        )
        let clockBoundaries = minutes.compactMap { minute in
            calendar.nextDate(
                after: date,
                matching: DateComponents(hour: minute / 60, minute: minute % 60, second: 0),
                matchingPolicy: .nextTime
            )
        }
        let candidates = clockBoundaries + holidayBoundaries.filter { $0 > date }
        return candidates.min() ?? date.addingTimeInterval(60 * 60)
    }

    private static func minutes(from start: Int, to end: Int) -> Int {
        (end - start + minutesPerDay) % minutesPerDay
    }
}
