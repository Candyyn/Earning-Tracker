import SwiftUI

/// One row per pay topic for a pay period, each showing its current value.
/// The same rows are used for the pay that applies now and for the history.
struct PaySettingsRows: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    var body: some View {
        if let setting = viewModel.settings.first(where: { $0.id == payPeriodID }) {
            row("Lön", systemImage: "banknote", value: setting.formattedWage, isAmount: true, identifier: "settings.wage") {
                WageSettingsView(viewModel: viewModel, payPeriodID: payPeriodID)
            }
            row("Skatt", systemImage: "building.columns", value: tax(setting), identifier: "settings.tax") {
                TaxSettingsView(viewModel: viewModel, payPeriodID: payPeriodID)
            }
            row("OB-tillägg", systemImage: "moon.stars", value: ob(setting), identifier: "settings.ob") {
                OBSettingsView(viewModel: viewModel, payPeriodID: payPeriodID)
            }
            if usesMonthlyHours(setting) {
                row("Timmar per månad", systemImage: "clock", value: hours(setting), identifier: "settings.hours") {
                    MonthHoursView(viewModel: viewModel, payPeriodID: payPeriodID)
                }
            }
        }
    }

    private func row(
        _ title: LocalizedStringKey,
        systemImage: String,
        value: String,
        isAmount: Bool = false,
        identifier: String,
        @ViewBuilder destination: @escaping () -> some View
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            LabeledContent {
                if isAmount {
                    HideableAmount(text: value)
                } else {
                    Text(value)
                }
            } label: {
                Label(title, systemImage: systemImage)
            }
        }
        .accessibilityIdentifier(identifier)
    }

    private func tax(_ setting: PaySettings) -> String {
        setting.taxMode == .table
            ? String(localized: "Skattetabell")
            : setting.taxRate.formatted(.percent.precision(.fractionLength(0...2)).locale(SwedishMarket.locale))
    }

    private func ob(_ setting: PaySettings) -> String {
        setting.obProfile == .custom ? String(localized: "Egna belopp") : String(localized: "Standard")
    }

    private func hours(_ setting: PaySettings) -> String {
        setting.payType == .monthly
            ? ""
            : setting.expectedMonthlyHours.formatted(.number.precision(.fractionLength(0...1)).locale(SwedishMarket.locale))
    }

    /// Hourly pay needs the hours for the tax table. A monthly salary only
    /// uses hours that were entered for single months.
    private func usesMonthlyHours(_ setting: PaySettings) -> Bool {
        setting.payType == .monthly ? !viewModel.monthHours.isEmpty : setting.taxMode == .table
    }
}

extension PaySettings {
    /// The wage with its unit, such as "185,00 kr/tim".
    var formattedWage: String {
        payType == .monthly
            ? String(localized: "\(SwedishMarket.currency(monthlySalary)) per månad")
            : "\(SwedishMarket.currencyWithOre(hourlyRate))/\(String(localized: "tim"))"
    }
}

struct WageSettingsView: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    private var setting: PaySettings? {
        viewModel.settings.first(where: { $0.id == payPeriodID })
    }

    var body: some View {
        Form {
            if let setting {
                Section {
                    PayTypePicker(selection: Binding(
                        get: { setting.payType },
                        set: { viewModel.updatePayType(for: payPeriodID, to: $0) }
                    ))

                    if setting.payType == .monthly {
                        LabeledContent("Månadslön") {
                            TextField("Månadslön", value: monthlySalaryBinding, format: .kronorInput)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.decimalPad)
                                .privacySensitive()
                                .accessibilityIdentifier("payPeriod.monthlySalary")
                        }
                        EmploymentRateField(viewModel: viewModel, payPeriodID: payPeriodID, showsIcon: false)
                    } else {
                        LabeledContent("Timlön") {
                            TextField("Timlön", value: hourlyRateBinding, format: .kronorInput)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.decimalPad)
                                .privacySensitive()
                        }
                        LabeledContent("Semesterersättning") {
                            PercentageField(title: "Semesterersättning", value: vacationBinding)
                        }
                    }
                } footer: {
                    if setting.payType == .monthly {
                        Text("Varje månad ger hela månadslönen plus OB. Den räknas upp i takt med passen du har lagt in. Sysselsättningsgraden används när månadens schema inte är komplett.")
                    } else {
                        Text("Bruttolön per timme, före skatt, utan OB. Semesterersättningen är minst 12 % enligt lag; många avtal har 12,5 % eller mer.")
                    }
                }
            }
        }
        .navigationTitle("Lön")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }

    private var hourlyRateBinding: Binding<Decimal> {
        Binding(
            get: { setting?.hourlyRate ?? 0 },
            set: { viewModel.updateHourlyRate(for: payPeriodID, to: $0) }
        )
    }

    private var monthlySalaryBinding: Binding<Decimal> {
        Binding(
            get: { setting?.monthlySalary ?? 0 },
            set: { viewModel.updateMonthlySalary(for: payPeriodID, to: $0) }
        )
    }

    private var vacationBinding: Binding<Decimal> {
        Binding(
            get: { (setting?.vacationBonusRate ?? PaySettings.defaultVacationBonusRate) * 100 },
            set: { viewModel.updateRate(\.vacationBonusRate, for: payPeriodID, to: $0 / 100) }
        )
    }
}

struct TaxSettingsView: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    var body: some View {
        Form {
            TaxSettingsSection(viewModel: viewModel, payPeriodID: payPeriodID, showsMonthlyHours: false)
        }
        .navigationTitle("Skatt")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }
}

/// OB amounts, when they apply, and what an hour gives after tax.
struct OBSettingsView: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    var body: some View {
        Form {
            OBSettingsSection(viewModel: viewModel, payPeriodID: payPeriodID)
            OBWindowsSection(viewModel: viewModel, payPeriodID: payPeriodID)
            if let rates = viewModel.currentRates(for: payPeriodID) {
                CalculatedRatesSection(rates: rates)
            }
        }
        .accessibilityIdentifier("ob.list")
        .navigationTitle("OB-tillägg")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }
}

/// Every pay period, newest first.
struct PayHistoryView: View {
    @Bindable var viewModel: SettingsViewModel
    @State private var pendingDeletion: PaySettings?

    var body: some View {
        List {
            Section {
                ForEach(viewModel.settings.sorted(by: { $0.startRange > $1.startRange })) { setting in
                    NavigationLink {
                        PayPeriodDetailView(viewModel: viewModel, payPeriodID: setting.id)
                    } label: {
                        PayPeriodRow(setting: setting, isActive: viewModel.currentPayPeriodID == setting.id)
                    }
                    .accessibilityIdentifier("settings.payPeriodRow")
                    .swipeActions {
                        Button("Ta bort", systemImage: "trash", role: .destructive) {
                            pendingDeletion = setting
                        }
                        .disabled(viewModel.settings.count == 1)
                    }
                }
            } footer: {
                Text("Rätt löneperiod väljs automatiskt utifrån när varje pass ligger.")
            }
        }
        .navigationTitle("Lönehistorik")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.createPayPeriod()
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Lägg till löneperiod")
                .accessibilityIdentifier("settings.addPayPeriod")
            }
        }
        .confirmationDialog(
            "Ta bort löneperiod?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { setting in
            Button("Ta bort löneperiod", role: .destructive) {
                viewModel.deletePayPeriod(id: setting.id)
                pendingDeletion = nil
            }
            Button("Avbryt", role: .cancel) {}
        } message: { _ in
            Text("Angränsande löneperiod förlängs så att lönehistoriken förblir sammanhängande.")
        }
    }
}
