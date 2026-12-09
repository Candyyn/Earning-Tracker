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

    var doubleValue: Double {
        NSDecimalNumber(decimal: self).doubleValue
    }

    func multiplied(by scalar: Double) -> Decimal {
        self * Decimal(scalar)
    }

    func clamped(to range: ClosedRange<Decimal>) -> Decimal {
        Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
    }
}
