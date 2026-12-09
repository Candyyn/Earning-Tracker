import Foundation

enum SwedishMarket {
    nonisolated static let locale = Locale(identifier: "sv_SE")
    nonisolated static let timeZone = TimeZone(identifier: "Europe/Stockholm") ?? .current

    /// Pay rules (OB hours, holidays, months) follow Swedish local time, so
    /// all pay math uses this calendar regardless of the device's time zone.
    nonisolated static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        return calendar
    }()

    static func currency(_ amount: Decimal, fractionLength: Int = 0) -> String {
        amount.formatted(
            .currency(code: "SEK")
                .locale(locale)
                .precision(.fractionLength(fractionLength))
        )
    }

    static func currencyWithOre(_ amount: Decimal) -> String {
        amount.formatted(.currency(code: "SEK").locale(locale))
    }

    static func hours(_ hours: Double) -> String {
        String(localized: "\(hours.formatted(.number.locale(locale).precision(.fractionLength(0...1)))) tim")
    }
}
