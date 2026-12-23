import SwiftUI

struct ShiftTypeBreakdown: Identifiable {
    let type: ShiftType
    let shiftCount: Int
    let hours: Double

    var id: ShiftType { type }
}

/// The month on one row; the details are a tap away.
struct MonthSummaryRow: View {
    let shiftCount: Int
    let hours: Double
    let earnings: Decimal

    var body: some View {
        LabeledContent {
            HideableAmount(text: SwedishMarket.currencyWithOre(earnings))
        } label: {
            Text("\(shiftCount) pass · \(SwedishMarket.hours(hours))")
                .fontWeight(.semibold)
                .monospacedDigit()
        }
    }
}

/// Hours and shifts by type for one month.
struct MonthSummaryView: View {
    let month: Date
    let shiftCount: Int
    let hours: Double
    let earnings: Decimal
    let breakdown: [ShiftTypeBreakdown]

    var body: some View {
        List {
            Section {
                LabeledContent("Pass", value: shiftCount.formatted(.number.locale(SwedishMarket.locale)))
                LabeledContent("Timmar", value: SwedishMarket.hours(hours))
                LabeledContent("Beräknat") {
                    HideableAmount(text: SwedishMarket.currencyWithOre(earnings))
                }
            }

            Section("Timmar per typ") {
                ForEach(breakdown) { item in
                    LabeledContent {
                        Text(SwedishMarket.hours(item.hours))
                            .monospacedDigit()
                    } label: {
                        Label {
                            Text(item.type.displayName)
                            Text(shiftCountText(item.shiftCount))
                        } icon: {
                            Image(systemName: item.type.systemImage)
                                .foregroundStyle(item.type.tint)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .navigationTitle(Text(month, format: SwedishMarket.dateFormat().month(.wide).year()))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("shifts.monthSummary")
    }

    private func shiftCountText(_ count: Int) -> String {
        switch count {
        case 0: String(localized: "Del av blandade pass")
        case 1: String(localized: "Huvudtyp för 1 pass")
        default: String(localized: "Huvudtyp för \(count) pass")
        }
    }
}
