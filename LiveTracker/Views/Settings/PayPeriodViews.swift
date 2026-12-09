import SwiftUI

struct PayPeriodRow: View {
    let setting: PaySettings
    let isActive: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "banknote")
                .foregroundStyle(.green)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(SwedishMarket.currencyWithOre(setting.hourlyRate))
                    .font(.body.weight(.medium))
                    .privacySensitive()
                Text(PayPeriodFormatting.range(setting))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if isActive {
                Label("Aktiv", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct PayPeriodDetailView: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    private var setting: PaySettings? {
        viewModel.settings.first(where: { $0.id == payPeriodID })
    }

    var body: some View {
        Form {
            if let setting {
                Section {
                    LabeledContent {
                        TextField("Timlön", value: hourlyRateBinding, format: .currency(code: "SEK").locale(SwedishMarket.locale))
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .privacySensitive()
                    } label: {
                        Label("Timlön", systemImage: "banknote")
                    }

                    LabeledContent {
                        PercentageField(title: "Semesterersättning", value: percentageBinding(\.vacationBonusRate, default: PaySettings.defaultVacationBonusRate))
                    } label: {
                        Label("Semesterersättning", systemImage: "beach.umbrella")
                    }
                } header: {
                    Text("Bruttolön")
                } footer: {
                    Text("När ett värde ändras räknas alla uppskattade nettobelopp nedan om.")
                }

                TaxSettingsSection(viewModel: viewModel, payPeriodID: payPeriodID)
                OBSettingsSection(viewModel: viewModel, payPeriodID: payPeriodID)

                Section {
                    DatePicker("Börjar", selection: startDateBinding, displayedComponents: .date)
                    DatePicker("Slutar", selection: endDateBinding, displayedComponents: .date)
                } header: {
                    Text("Giltighetsperiod")
                } footer: {
                    Text("Angränsande perioder justeras automatiskt för att undvika glapp och överlapp.")
                }

                Section {
                    CalculatedRateRow(title: "Dag", detail: "08:00-18:00", systemImage: "sun.max", value: setting.dayRate)
                    CalculatedRateRow(title: "Kväll", detail: "18:00-24:00", systemImage: "sunset", value: setting.eveningRate)
                    CalculatedRateRow(title: "Natt", detail: "00:00-08:00", systemImage: "moon", value: setting.nightRate)
                    CalculatedRateRow(title: "Helg", systemImage: "calendar", value: setting.weekendRate)
                    CalculatedRateRow(title: "Storhelg A", systemImage: "flag", value: setting.holidayRateA)
                    CalculatedRateRow(title: "Storhelg B", systemImage: "star", value: setting.holidayRateB)
                } header: {
                    Text("Uppskattade nettobelopp")
                } footer: {
                    Text("Per timme, inklusive semesterersättning, preliminärskatt och OB-tillägg.")
                }
            } else {
                ContentUnavailableView("Löneperioden är inte tillgänglig", systemImage: "banknote")
            }
        }
        .navigationTitle("Löneperiod")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }

    private var hourlyRateBinding: Binding<Decimal> {
        Binding(
            get: { setting?.hourlyRate ?? 0 },
            set: { viewModel.updateHourlyRate(for: payPeriodID, to: $0) }
        )
    }

    private func percentageBinding(
        _ keyPath: WritableKeyPath<PaySettings, Decimal>,
        default defaultRate: Decimal
    ) -> Binding<Decimal> {
        Binding(
            get: { (setting?[keyPath: keyPath] ?? defaultRate) * 100 },
            set: { viewModel.updateRate(keyPath, for: payPeriodID, to: $0 / 100) }
        )
    }

    private var startDateBinding: Binding<Date> {
        Binding(
            get: { setting?.startRange ?? .now },
            set: { viewModel.updateStartDate(for: payPeriodID, to: $0) }
        )
    }

    private var endDateBinding: Binding<Date> {
        Binding(
            get: {
                guard let endRange = setting?.endRange else { return .now }
                return SwedishMarket.calendar.date(byAdding: .day, value: -1, to: endRange) ?? endRange
            },
            set: { inclusiveEnd in
                let exclusiveEnd = SwedishMarket.calendar.date(byAdding: .day, value: 1, to: inclusiveEnd) ?? inclusiveEnd
                viewModel.updateEndDate(for: payPeriodID, to: exclusiveEnd)
            }
        )
    }
}

private struct CalculatedRateRow: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey? = nil
    let systemImage: String
    let value: Decimal

    var body: some View {
        LabeledContent {
            Text(SwedishMarket.currencyWithOre(value))
                .monospacedDigit()
                .privacySensitive()
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private enum PayPeriodFormatting {
    static func range(_ setting: PaySettings) -> String {
        let inclusiveEnd = SwedishMarket.calendar.date(byAdding: .day, value: -1, to: setting.endRange) ?? setting.endRange
        return "\(setting.startRange.formatted(.dateTime.locale(SwedishMarket.locale).day().month(.abbreviated).year())) - \(inclusiveEnd.formatted(.dateTime.locale(SwedishMarket.locale).day().month(.abbreviated).year()))"
    }
}

struct PercentageField: View {
    let title: LocalizedStringKey
    @Binding var value: Decimal

    init(title: LocalizedStringKey, value: Binding<Decimal>) {
        self.title = title
        _value = value
    }

    var body: some View {
        HStack(spacing: 4) {
            TextField(title, value: $value, format: .number.precision(.fractionLength(0...2)))
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
            Text("%")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: 140)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text("\(value.formatted(.number.precision(.fractionLength(0...2)))) procent"))
    }
}

/// Tax settings for one pay period; also used by first-run setup.
struct TaxSettingsSection: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    private var setting: PaySettings? {
        viewModel.settings.first(where: { $0.id == payPeriodID })
    }

    var body: some View {
        Section {
            Picker(selection: modeBinding) {
                Text("Skattetabell").tag(TaxMode.table)
                Text("Fast procent").tag(TaxMode.flat)
            } label: {
                Label("Preliminärskatt", systemImage: "building.columns")
            }

            if setting?.taxMode == .flat {
                LabeledContent {
                    PercentageField(title: "Skatt", value: rateBinding(\.taxRate))
                } label: {
                    Label("Skatt", systemImage: "percent")
                }
            } else {
                LabeledContent {
                    PercentageField(title: "Kommunalskatt", value: rateBinding(\.municipalTaxRate))
                } label: {
                    Label("Kommunalskatt", systemImage: "mappin.and.ellipse")
                }
                LabeledContent {
                    TextField("Timmar per månad", value: hoursBinding, format: .number.precision(.fractionLength(0...1)))
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.decimalPad)
                        .frame(maxWidth: 140)
                } label: {
                    Label("Timmar per månad", systemImage: "clock")
                }
                if let setting {
                    LabeledContent("Dras i skatt") {
                        Text(setting.withholdingRate.formatted(.percent.precision(.fractionLength(1)).locale(SwedishMarket.locale)))
                            .monospacedDigit()
                    }
                }
                if !SwedishIncomeTax.hasRules(for: currentYear) {
                    MissingTaxRulesNotice(year: currentYear)
                }
            }
        } header: {
            Text("Skatt")
        } footer: {
            if setting?.taxMode == .flat {
                Text("Använd fast procent för extrajobb (sidoinkomst, oftast 30 %) eller om du har jämkning.")
            } else {
                Text("Kommunalskatten står på ditt skattebesked eller lönebesked (kommun och region tillsammans). Timmar per månad avgör vilken nivå i skattetabellen som gäller.")
            }
        }
    }

    private var currentYear: Int {
        SwedishMarket.calendar.component(.year, from: .now)
    }

    private var modeBinding: Binding<TaxMode> {
        Binding(
            get: { setting?.taxMode ?? .table },
            set: { viewModel.updateTaxMode(for: payPeriodID, to: $0) }
        )
    }

    private func rateBinding(_ keyPath: WritableKeyPath<PaySettings, Decimal>) -> Binding<Decimal> {
        Binding(
            get: { (setting?[keyPath: keyPath] ?? 0) * 100 },
            set: { newValue in
                if keyPath == \PaySettings.municipalTaxRate {
                    viewModel.updateMunicipalTaxRate(for: payPeriodID, to: newValue / 100)
                } else {
                    viewModel.updateRate(keyPath, for: payPeriodID, to: newValue / 100)
                }
            }
        )
    }

    private var hoursBinding: Binding<Decimal> {
        Binding(
            get: { setting?.expectedMonthlyHours ?? PaySettings.standardHoursPerMonth },
            set: { viewModel.updateExpectedMonthlyHours(for: payPeriodID, to: $0) }
        )
    }
}

/// Unsocial-hours (OB) settings for one pay period; also used by first-run setup.
struct OBSettingsSection: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    private static let editableTypes: [ShiftType] = [.evening, .night, .weekend, .holiday, .holidayMajor]

    private var setting: PaySettings? {
        viewModel.settings.first(where: { $0.id == payPeriodID })
    }

    var body: some View {
        Section {
            Picker(selection: profileBinding) {
                Text("Månadslön ÷ 600/400/300/150").tag(OBProfile.monthlySalaryDivisors)
                Text("Egna belopp").tag(OBProfile.custom)
            } label: {
                Label("OB-regler", systemImage: "moon.stars")
            }

            if let setting {
                ForEach(Self.editableTypes, id: \.self) { type in
                    LabeledContent {
                        if setting.obProfile == .custom {
                            TextField(type.displayName, value: amountBinding(for: type), format: .number.precision(.fractionLength(0...2)))
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.decimalPad)
                                .frame(maxWidth: 120)
                        } else {
                            Text(SwedishMarket.currencyWithOre(setting.activeOB[type]))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(type.displayName)
                            Text(type.obWindowDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            Text("OB-tillägg per timme")
        } footer: {
            Text("Standardformeln följer kommunala och regionala avtal. Har du ett annat avtal, till exempel Handels eller Unionen, välj Egna belopp och fyll i kronor per timme från avtalet eller lönebeskedet. Tidsgränserna (kväll 18-24, natt 00-08, helg och storhelger) är desamma.")
        }
    }

    private var profileBinding: Binding<OBProfile> {
        Binding(
            get: { setting?.obProfile ?? .monthlySalaryDivisors },
            set: { viewModel.updateOBProfile(for: payPeriodID, to: $0) }
        )
    }

    private func amountBinding(for type: ShiftType) -> Binding<Decimal> {
        Binding(
            get: { setting?.customOB[type] ?? 0 },
            set: { viewModel.updateCustomOB(for: payPeriodID, type: type, to: $0) }
        )
    }
}

extension ShiftType {
    var obWindowDescription: LocalizedStringKey {
        switch self {
        case .day: "Vardagar 08-18"
        case .evening: "Vardagar 18-24"
        case .night: "Vardagar 00-08"
        case .weekend: "Lördag och söndag"
        case .holiday: "Trettondagen, 1 maj, Kristi himmelsfärd, nationaldagen, alla helgons dag"
        case .holidayMajor: "Påsk, pingst, midsommar, jul och nyår"
        }
    }
}
