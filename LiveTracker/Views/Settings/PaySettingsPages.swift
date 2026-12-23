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
            // Hourly pay takes its hours from the shifts. A monthly salary only
            // needs them where single months have been set by hand.
            if setting.payType == .monthly, !viewModel.monthHours.isEmpty {
                row("Timmar per månad", systemImage: "clock", value: "", identifier: "settings.hours") {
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
        guard setting.taxMode == .table else { return setting.taxRate.formattedTaxRate }
        if let rate = viewModel.currentRates(for: setting.id)?.adjustedTaxRate {
            return String(localized: "Jämkning \(rate.formattedTaxRate)")
        }
        return String(localized: "Skattetabell")
    }

    private func ob(_ setting: PaySettings) -> String {
        setting.obProfile == .custom ? String(localized: "Egna belopp") : String(localized: "Standard")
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
    let viewModel: SettingsViewModel
    let payPeriodID: UUID

    var body: some View {
        PayEditPage(viewModel: viewModel, payPeriodID: payPeriodID, title: "Lön") { draft in
            WageSettingsSection(viewModel: draft, payPeriodID: payPeriodID)
        }
    }
}

struct WageSettingsSection: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    private var setting: PaySettings? {
        viewModel.settings.first(where: { $0.id == payPeriodID })
    }

    var body: some View {
        if let setting {
            Section {
                PayTypePicker(selection: Binding(
                    get: { setting.payType },
                    set: { viewModel.updatePayType(for: payPeriodID, to: $0) }
                ))

                if setting.payType == .monthly {
                    LabeledContent("Månadslön") {
                        DecimalField(String(localized: "Månadslön"), value: monthlySalaryBinding, format: DecimalField.kronor)
                            .privacySensitive()
                            .accessibilityIdentifier("payPeriod.monthlySalary")
                    }
                    EmploymentRateField(viewModel: viewModel, payPeriodID: payPeriodID, showsIcon: false)
                } else {
                    LabeledContent("Timlön") {
                        DecimalField(String(localized: "Timlön"), value: hourlyRateBinding, format: DecimalField.kronor)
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
    let viewModel: SettingsViewModel
    let payPeriodID: UUID

    var body: some View {
        PayEditPage(viewModel: viewModel, payPeriodID: payPeriodID, title: "Skatt") { draft in
            TaxSettingsSection(viewModel: draft, payPeriodID: payPeriodID)
            if draft.settings.first?.taxMode == .table {
                Section {
                    NavigationLink {
                        TaxAdjustmentsView(viewModel: viewModel)
                    } label: {
                        LabeledContent("Jämkning") {
                            Text(viewModel.taxAdjustment(in: WorkMonth(containing: .now))?.rate.formattedTaxRate
                                ?? String(localized: "Ingen"))
                        }
                    }
                    .accessibilityIdentifier("settings.taxAdjustments")
                } footer: {
                    Text("Lägg in beslutet från Skatteverket om du har jämkning.")
                }
            }
        }
    }
}

/// OB amounts, when they apply, and what an hour gives after tax.
struct OBSettingsView: View {
    let viewModel: SettingsViewModel
    let payPeriodID: UUID

    var body: some View {
        PayEditPage(viewModel: viewModel, payPeriodID: payPeriodID, title: "OB-tillägg") { draft in
            OBSettingsSection(viewModel: draft, payPeriodID: payPeriodID)
            OBWindowsSection(viewModel: draft, payPeriodID: payPeriodID)
            if let rates = draft.currentRates(for: payPeriodID) {
                CalculatedRatesSection(rates: rates)
            }
        }
    }
}

/// Every pay period, newest first.
struct PayHistoryView: View {
    @Bindable var viewModel: SettingsViewModel
    @State private var pendingDeletion: PaySettings?
    @State private var isAddingWage = false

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
                    isAddingWage = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Lägg till ny lön")
                .accessibilityIdentifier("settings.addPayPeriod")
            }
        }
        .sheet(isPresented: $isAddingWage) {
            NewWageSheet(viewModel: viewModel)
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
