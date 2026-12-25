import SwiftUI

/// First-run setup: wage, tax, OB rules and calendar, then the dashboard.
struct OnboardingView: View {
    @Bindable var settings: SettingsViewModel
    var earningsViewModel: EarningsViewModel

    @State private var step: Step = .welcome
    @State private var calendarError: String?
    @State private var isConnecting = false
    @State private var wageText = ""

    enum Step: Int, CaseIterable {
        case welcome, wage, tax, ob, calendar
    }

    private var payPeriodID: UUID? {
        settings.settings.first?.id
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .welcome: welcome
                case .wage: wage
                case .tax: tax
                case .ob: ob
                case .calendar: calendar
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    // Decimal pads have no return key; this ends editing in any
                    // field on every step.
                    Button("Stäng tangentbord") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                        .accessibilityIdentifier("onboarding.dismissKeyboard")
                }
                if step != .welcome {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Tillbaka") { move(by: -1) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        if step == .calendar {
                            settings.hasCompletedOnboarding = true
                        } else {
                            move(by: 1)
                        }
                    } label: {
                        Text(step == .calendar ? "Klar" : "Fortsätt")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(step == .wage && !settings.hasConfiguredPay)
                    .accessibilityIdentifier("onboarding.next")

                    Text("Steg \(step.rawValue + 1) av \(Step.allCases.count)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .background(.bar)
            }
        }
        .alert("Kalenderproblem", isPresented: Binding(
            get: { calendarError != nil },
            set: { if !$0 { calendarError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(calendarError ?? "")
        }
        .alert("Inställningsproblem", isPresented: Binding(
            get: { settings.persistenceError != nil },
            set: { if !$0 { settings.persistenceError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(settings.persistenceError ?? "")
        }
    }

    private var title: LocalizedStringKey {
        switch step {
        case .welcome: "Välkommen"
        case .wage: "Lön"
        case .tax: "Skatt"
        case .ob: "OB-tillägg"
        case .calendar: "Kalender"
        }
    }

    private func move(by offset: Int) {
        guard let next = Step(rawValue: step.rawValue + offset) else { return }
        withAnimation { step = next }
    }

    // MARK: - Steps

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Image(systemName: "banknote")
                    .font(.system(.largeTitle))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text("Se vad du tjänar medan du jobbar")
                    .font(.title.bold())
                VStack(alignment: .leading, spacing: 16) {
                    feature("clock", "Intjänat räknas upp live under passet, med rätt OB för kväll, natt, helg och storhelg.")
                    feature("building.columns", "Nettobeloppen använder Skatteverkets skattetabeller för din kommun.")
                    feature("calendar", "Passen kan synkas med en kalender i iCloud.")
                }
                Text("Det tar ungefär en minut. Allt kan ändras senare under Inställningar.")
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
    }

    private func feature(_ systemImage: String, _ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
        }
    }

    private var wage: some View {
        Form {
            Section {
                PayTypePicker(selection: Binding(
                    get: { payType },
                    set: { type in
                        settings.updateAllPeriods { $0.switchPayType(to: type) }
                        showStoredWage()
                    }
                ))
                LabeledContent {
                    // Text, not a value field, so the wage applies while typing
                    // and Continue enables without ending the edit first.
                    TextField(payType == .monthly ? "Månadslön" : "Timlön", text: $wageText)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("onboarding.hourlyRate")
                        .onAppear { showStoredWage() }
                        .onChange(of: wageText) { _, text in
                            applyWage(text)
                        }
                } label: {
                    Label(payType == .monthly ? "Månadslön (kr)" : "Timlön (kr)", systemImage: "banknote")
                }
                if payType == .monthly {
                    if let payPeriodID {
                        EmploymentRateField(viewModel: settings, payPeriodID: payPeriodID)
                    }
                } else {
                    LabeledContent {
                        PercentageField(title: "Semesterersättning", value: vacationBinding)
                    } label: {
                        Label("Semesterersättning", systemImage: "beach.umbrella")
                    }
                }
            } footer: {
                if payType == .monthly {
                    Text("Din bruttolön per månad, före skatt och utan OB, så som den står på lönebeskedet. Jobbar du heltid behöver du inte ändra sysselsättningsgraden.")
                } else {
                    Text("Bruttolön per timme, före skatt, utan OB. Semesterersättningen är minst 12 % enligt lag; många avtal har 12,5 % eller mer.")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private var tax: some View {
        if let payPeriodID {
            Form {
                TaxSettingsSection(viewModel: settings, payPeriodID: payPeriodID)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    @ViewBuilder
    private var ob: some View {
        if let payPeriodID {
            Form {
                OBSettingsSection(viewModel: settings, payPeriodID: payPeriodID)
                OBWindowsSection(viewModel: settings, payPeriodID: payPeriodID)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var calendar: some View {
        let calendarSync = earningsViewModel.calendarSync
        return Form {
            Section {
                switch calendarSync.state {
                case .connected, .failed:
                    NavigationLink {
                        CalendarPickerView(earningsViewModel: earningsViewModel)
                    } label: {
                        LabeledContent {
                            Text(calendarSync.selectedCalendarTitle ?? String(localized: "Välj"))
                        } label: {
                            Label("Kalender", systemImage: "calendar")
                        }
                    }
                case .denied:
                    Label("Kalenderåtkomst är avstängd. Du kan slå på den i Inställningar senare.", systemImage: "calendar.badge.exclamationmark")
                case .syncing:
                    ProgressView()
                case .disconnected:
                    Button("Anslut kalender", systemImage: "calendar.badge.plus") {
                        connect()
                    }
                    .disabled(isConnecting)
                }
            } footer: {
                Text("Valfritt. Med en kalender i iCloud finns passen på alla dina enheter och kan läggas in från Kalender-appen. Du kan också hoppa över det här och lägga in pass direkt i appen.")
            }
        }
    }

    private func connect() {
        isConnecting = true
        Task {
            defer { isConnecting = false }
            do {
                try await earningsViewModel.connectCalendar()
            } catch CalendarManagerError.calendarChoiceNeeded {
                // The picker below takes over.
            } catch {
                calendarError = error.localizedDescription
            }
        }
    }

    // MARK: - Bindings

    private func applyWage(_ text: String) {
        let rate = Decimal(userInput: text) ?? 0
        settings.updateAllPeriods {
            if $0.payType == .monthly {
                $0.monthlySalary = max(0, rate)
            } else {
                $0.hourlyRate = max(0, rate)
            }
        }
    }

    private var payType: PayType {
        settings.settings.first?.payType ?? .hourly
    }

    private func showStoredWage() {
        guard let setting = settings.settings.first else { return }
        let wage = setting.payType == .monthly ? setting.monthlySalary : setting.hourlyRate
        wageText = wage > 0 ? wage.formatted(.number.locale(SwedishMarket.locale).grouping(.never)) : ""
    }

    private var vacationBinding: Binding<Decimal> {
        Binding(
            get: { (settings.settings.first?.vacationBonusRate ?? PaySettings.defaultVacationBonusRate) * 100 },
            set: { percent in settings.updateAllPeriods { $0.vacationBonusRate = (percent / 100).clamped(to: 0...1) } }
        )
    }
}
