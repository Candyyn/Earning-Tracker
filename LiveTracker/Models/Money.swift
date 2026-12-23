import Foundation

extension Decimal {
    /// Swift float literals pass through `Double` (`0.07` becomes
    /// 0.07000000000000001024), which flips threshold comparisons and
    /// rounding. Rates and tax constants are parsed from their decimal text.
    nonisolated static func exact(_ literal: String) -> Decimal {
        guard let value = Decimal(string: literal, locale: Locale(identifier: "en_US_POSIX")) else {
            preconditionFailure("Invalid decimal literal \(literal)")
        }
        return value
    }

    /// Reads an amount the user typed. Decimal pads follow the device region, so
    /// both "182,50" and "182.50" must mean the same thing.
    nonisolated init?(userInput text: String) {
        var digits = text
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .filter { ("0"..."9").contains($0) || "-,.".contains($0) }
        if let separator = digits.last(where: { $0 == "," || $0 == "." }) {
            // A separator that repeats groups thousands.
            let isDecimal = digits.filter { $0 == separator }.count == 1
            let parts = digits.split(separator: separator, omittingEmptySubsequences: false)
                .map { $0.filter { $0 != "," && $0 != "." } }
            digits = parts.joined(separator: isDecimal ? "." : "")
        }
        guard digits.contains(where: \.isNumber),
              let value = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        self = value
    }

    var doubleValue: Double {
        NSDecimalNumber(decimal: self).doubleValue
    }

    func multiplied(by scalar: Double) -> Decimal {
        self * Decimal(scalar)
    }

    nonisolated func roundedToOre() -> Decimal {
        var input = self
        var result = Decimal()
        NSDecimalRound(&result, &input, 2, .plain)
        return result
    }

    func clamped(to range: ClosedRange<Decimal>) -> Decimal {
        Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
    }
}

/// Shows an editable amount as Swedish kronor and accepts either decimal
/// separator. The plain currency style reads "182.50" as 18 250 kr.
nonisolated struct KronorInputStyle: ParseableFormatStyle {
    struct Strategy: ParseStrategy {
        func parse(_ value: String) throws -> Decimal {
            guard let amount = Decimal(userInput: value) else { throw CocoaError(.formatting) }
            return amount
        }
    }

    var parseStrategy: Strategy { Strategy() }

    func format(_ value: Decimal) -> String {
        value.formatted(.currency(code: "SEK").locale(SwedishMarket.locale))
    }
}

extension FormatStyle where Self == KronorInputStyle {
    nonisolated static var kronorInput: Self { Self() }
}
