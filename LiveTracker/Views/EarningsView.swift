import SwiftUI

/// What the current month has earned so far, what it is expected to give, and
/// the tax refund forecast. Opened by tapping the amount on the dashboard.
struct EarningsView: View {
    var viewModel: EarningsViewModel

    var body: some View {
        // Leaves the live amount to its own row, so the month is not worked
        // out again every second during a shift.
        let month = viewModel.shiftRepository.currentMonthInterval
        let shifts = viewModel.currentMonthShifts
        let hours = viewModel.workedHoursByType(for: shifts, within: month)

        List {
            Section {
                EarnedSoFarRow(viewModel: viewModel)
                ExpectedRow(amount: month.map { viewModel.expectedEarnings(for: shifts, in: $0) } ?? 0)
            } header: {
                if let month {
                    Text(month.start, format: SwedishMarket.dateFormat().month(.wide).year())
                }
            } footer: {
                if viewModel.settingsVM.paySettings(for: .now)?.payType == .monthly {
                    Text("Efter preliminärskatt. Beräknat är hela månadslönen plus OB för alla pass som är inlagda i månaden.")
                } else {
                    Text("Efter preliminärskatt. Beräknat räknar med alla pass som är inlagda i månaden, även de som inte har varit än.")
                }
            }

            Section("Timmar per typ") {
                if shifts.isEmpty {
                    Text("Inga pass")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(ShiftType.allCases.filter { hours.hours(for: $0) > 0 }, id: \.self) { type in
                        LabeledContent {
                            Text(SwedishMarket.hours(hours.hours(for: type)))
                                .monospacedDigit()
                        } label: {
                            Label {
                                Text(type.displayName)
                            } icon: {
                                Image(systemName: type.systemImage)
                                    .foregroundStyle(type.tint)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    LabeledContent("Totalt") {
                        Text(SwedishMarket.hours(hours.total))
                            .monospacedDigit()
                    }
                    .fontWeight(.semibold)
                }
            }

            Section {
                NavigationLink {
                    TaxRefundView(earningsViewModel: viewModel)
                } label: {
                    Label("Skatteåterbäring", systemImage: "building.columns")
                }
                .accessibilityIdentifier("earnings.taxRefund")
            }
        }
        .accessibilityIdentifier("earnings.list")
        .navigationTitle("Intjänat")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct EarnedSoFarRow: View {
    var viewModel: EarningsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Intjänat hittills")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HideableAmount(text: SwedishMarket.currencyWithOre(viewModel.currentEarnings))
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText(value: viewModel.currentEarnings.doubleValue))
                .animation(.easeInOut(duration: 0.2), value: viewModel.currentEarnings)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("earnings.soFar")
    }
}

private struct ExpectedRow: View {
    let amount: Decimal
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        let text = SwedishMarket.currencyWithOre(amount)
        LabeledContent("Beräknat för månaden") {
            Text(text)
                .monospacedDigit()
                .privacySensitive()
        }
        // Spelled out: combining the row reads the amount twice.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Beräknat för månaden")
        .accessibilityValue(redactionReasons.contains(.privacy) ? Text("Belopp dolt") : Text(text))
        .accessibilityIdentifier("earnings.expected")
    }
}

/// An amount that VoiceOver does not read when amounts are hidden.
struct HideableAmount: View {
    let text: String
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        Text(text)
            .monospacedDigit()
            .privacySensitive()
            .accessibilityLabel(redactionReasons.contains(.privacy) ? Text("Belopp dolt") : Text(text))
    }
}
