import SwiftUI

struct PayPeriodRow: View {
    let setting: PaySettings
    let isActive: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HideableAmount(text: setting.formattedWage)
                    .font(.body.weight(.medium))
                Text(PayPeriodFormatting.range(setting))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if isActive {
                Text("Gäller nu")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// One pay period in the history: the same rows as in Settings, and its dates.
struct PayPeriodDetailView: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    private var setting: PaySettings? {
        viewModel.settings.first(where: { $0.id == payPeriodID })
    }

    var body: some View {
        Form {
            if setting != nil {
                Section {
                    PaySettingsRows(viewModel: viewModel, payPeriodID: payPeriodID)
                }
                Section {
                    DatePicker("Börjar", selection: startDateBinding, displayedComponents: .date)
                    DatePicker("Slutar", selection: endDateBinding, displayedComponents: .date)
                } header: {
                    Text("Giltighetsperiod")
                } footer: {
                    Text("Angränsande perioder justeras automatiskt för att undvika glapp och överlapp.")
                }
            } else {
                ContentUnavailableView("Löneperioden är inte tillgänglig", systemImage: "banknote")
            }
        }
        .navigationTitle("Löneperiod")
        .navigationBarTitleDisplayMode(.inline)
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

/// What one hour gives after tax for each shift type.
struct CalculatedRatesSection: View {
    let rates: PaySettings

    var body: some View {
        Section {
            CalculatedRateRow(title: "Dag", detail: rates.obWindows.timeRange(for: .day), systemImage: "sun.max", value: rates.dayRate)
            CalculatedRateRow(title: "Kväll", detail: rates.obWindows.timeRange(for: .evening), systemImage: "sunset", value: rates.eveningRate)
            CalculatedRateRow(title: "Natt", detail: rates.obWindows.timeRange(for: .night), systemImage: "moon", value: rates.nightRate)
            CalculatedRateRow(title: "Helg", detail: rates.obWindows.weekendDescription, systemImage: "calendar", value: rates.weekendRate)
            CalculatedRateRow(title: "Storhelg A", systemImage: "flag", value: rates.holidayRateA)
            CalculatedRateRow(title: "Storhelg B", systemImage: "star", value: rates.holidayRateB)
        } header: {
            Text("Uppskattade nettobelopp")
        } footer: {
            if rates.payType == .monthly {
                Text("Per timme den här månaden, efter preliminärskatt och med OB-tillägg. Beloppen varierar med månadens arbetstid.")
            } else {
                Text("Per timme, inklusive semesterersättning, preliminärskatt och OB-tillägg.")
            }
        }
    }
}

private struct CalculatedRateRow: View {
    let title: LocalizedStringKey
    var detail: String? = nil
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
        let format = SwedishMarket.dateFormat(locale: SwedishMarket.locale).day().month(.abbreviated).year()
        let start = setting.startRange.formatted(format)
        let end = inclusiveEnd.formatted(format)
        // The first and last periods are stored with far-off dates.
        let calendar = SwedishMarket.calendar
        let isOpenStart = calendar.component(.year, from: setting.startRange) <= 1990
        let isOpenEnd = calendar.component(.year, from: setting.endRange) >= 2100
        return switch (isOpenStart, isOpenEnd) {
        case (true, true): String(localized: "Tills vidare")
        case (true, false): String(localized: "Till och med \(end)")
        case (false, true): String(localized: "Från \(start)")
        case (false, false): "\(start) - \(end)"
        }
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
        .frame(maxWidth: 84)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text("\(value.formatted(.number.precision(.fractionLength(0...2)))) procent"))
    }
}

/// Tax settings for one pay period; also used by first-run setup.
struct TaxSettingsSection: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID
    /// Off in Settings, where the hours have a page of their own.
    var showsMonthlyHours = true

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
                // A monthly salary sets the tax level by itself.
                if showsMonthlyHours, setting?.payType != .monthly {
                    MonthlyHoursField(viewModel: viewModel, payPeriodID: payPeriodID)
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
        } footer: {
            if setting?.taxMode == .flat {
                Text("Använd fast procent för extrajobb (sidoinkomst, oftast 30 %) eller om du har jämkning.")
            } else {
                setting?.payType == .monthly
                    ? Text("Kommunalskatten står på ditt skattebesked eller lönebesked (kommun och region tillsammans).")
                    : Text("Kommunalskatten står på ditt skattebesked eller lönebesked (kommun och region tillsammans). Timmar per månad avgör vilken nivå i skattetabellen som gäller.")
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
}

struct PayTypePicker: View {
    @Binding var selection: PayType

    var body: some View {
        Picker("Löneform", selection: $selection) {
            Text("Timlön").tag(PayType.hourly)
            Text("Månadslön").tag(PayType.monthly)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("pay.type")
    }
}

struct MonthlyHoursField: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    private var setting: PaySettings? {
        viewModel.settings.first(where: { $0.id == payPeriodID })
    }

    var body: some View {
        LabeledContent {
            TextField("Timmar per månad", value: hoursBinding, format: .number.precision(.fractionLength(0...1)))
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
                .frame(maxWidth: 84)
        } label: {
            Label("Timmar per månad", systemImage: "clock")
        }
    }

    private var hoursBinding: Binding<Decimal> {
        Binding(
            get: { setting?.expectedMonthlyHours ?? PaySettings.standardHoursPerMonth },
            set: { viewModel.updateExpectedMonthlyHours(for: payPeriodID, to: $0) }
        )
    }
}

struct EmploymentRateField: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID
    var showsIcon = true

    var body: some View {
        LabeledContent {
            PercentageField(title: "Sysselsättningsgrad", value: Binding(
                get: { (viewModel.settings.first(where: { $0.id == payPeriodID })?.employmentRate ?? 1) * 100 },
                set: { viewModel.updateEmploymentRate(for: payPeriodID, to: $0 / 100) }
            ))
        } label: {
            if showsIcon {
                Label("Sysselsättningsgrad", systemImage: "person.crop.circle.badge.clock")
            } else {
                Text("Sysselsättningsgrad")
            }
        }
    }
}

/// Working hours month by month, for months that differ from the usual.
struct MonthHoursView: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID
    @State private var year = WorkMonth(containing: .now).year

    var body: some View {
        Form {
            // A monthly salary works out its own usual hours.
            if viewModel.settings.first(where: { $0.id == payPeriodID })?.payType == .hourly {
                Section {
                    MonthlyHoursField(viewModel: viewModel, payPeriodID: payPeriodID)
                } footer: {
                    Text("Din vanliga arbetstid. Den avgör vilken nivå i skattetabellen som gäller.")
                }
            }
            Section {
                Stepper(value: $year, in: 2000...2099) {
                    Text(verbatim: String(year))
                        .monospacedDigit()
                }
                .accessibilityIdentifier("monthHours.year")
            }
            Section {
                ForEach(1...12, id: \.self) { number in
                    let month = WorkMonth(year: year, month: number)
                    let name = month.start.formatted(SwedishMarket.dateFormat().month(.wide)).localizedCapitalized
                    LabeledContent(name) {
                        TextField(
                            name,
                            value: hoursBinding(month),
                            format: .number.precision(.fractionLength(0...2)),
                            prompt: Text(viewModel.usualHours(in: month).formatted(.number.precision(.fractionLength(0...2))))
                        )
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("monthHours.\(number)")
                    }
                    // A new field per year, so text never carries over.
                    .id(month)
                }
            } header: {
                Text("Månader som avviker")
            } footer: {
                Text("Lämna tomt för att använda de vanliga timmarna. Med månadslön används timmarna bara när månadens schema inte är komplett.")
            }
        }
        .navigationTitle("Timmar per månad")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }

    private func hoursBinding(_ month: WorkMonth) -> Binding<Decimal?> {
        Binding(
            get: { viewModel.monthHours[month] },
            set: { viewModel.updateHours(in: month, to: $0) }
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
                            Text(setting.obWindows.description(for: type))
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
            Text("Standardformeln följer kommunala och regionala avtal. Har du ett annat avtal, till exempel Handels eller Unionen, välj Egna belopp och fyll i kronor per timme från avtalet eller lönebeskedet. När tilläggen gäller ställer du in under OB-tider.")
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

/// When the OB rates apply for one pay period; also used by first-run setup.
struct OBWindowsSection: View {
    @Bindable var viewModel: SettingsViewModel
    let payPeriodID: UUID

    private static let friday = 4
    private static let saturday = 5
    private static let sunday = 6
    private static let nextMonday = 7

    private var windows: OBWindows {
        viewModel.settings.first(where: { $0.id == payPeriodID })?.obWindows ?? .standard
    }

    var body: some View {
        Section {
            timePicker("Dag börjar", \.dayStart, identifier: "ob.dayStart")
            timePicker("Kväll börjar", \.eveningStart, identifier: "ob.eveningStart")
            timePicker("Natt börjar", \.nightStart, identifier: "ob.nightStart")

            Picker("Helg börjar", selection: dayBinding(\.weekendStart)) {
                Text("Fredag").tag(Self.friday)
                Text("Lördag").tag(Self.saturday)
            }
            timePicker("Helg börjar kl.", \.weekendStart, identifier: "ob.weekendStart")
            Picker("Helg slutar", selection: dayBinding(\.weekendEnd)) {
                Text("Söndag").tag(Self.sunday)
                Text("Måndag").tag(Self.nextMonday)
            }
            timePicker("Helg slutar kl.", \.weekendEnd, identifier: "ob.weekendEnd")

            if windows != .standard {
                Button("Återställ standardtider") {
                    viewModel.updateOBWindows(for: payPeriodID) { $0 = .standard }
                }
                .accessibilityIdentifier("ob.reset")
            }
        } header: {
            Text("OB-tider")
        } footer: {
            Text("Dag, kväll och natt gäller tills nästa börjar. Om till exempel kväll och natt börjar samtidigt används inte kväll. Storhelgernas tider kan inte ändras.")
        }
    }

    private func timePicker(
        _ title: LocalizedStringKey,
        _ keyPath: WritableKeyPath<OBWindows, Int>,
        identifier: String
    ) -> some View {
        DatePicker(title, selection: timeBinding(keyPath), displayedComponents: .hourAndMinute)
            .environment(\.locale, SwedishMarket.locale)
            .environment(\.calendar, SwedishMarket.calendar)
            .environment(\.timeZone, SwedishMarket.timeZone)
            .accessibilityIdentifier(identifier)
    }

    /// The time of day, keeping the weekday of the weekend's start and end.
    private func timeBinding(_ keyPath: WritableKeyPath<OBWindows, Int>) -> Binding<Date> {
        let calendar = SwedishMarket.calendar
        // Any day without a clock change works; only the time is used.
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1)) ?? .distantPast
        return Binding(
            get: {
                let minute = windows[keyPath: keyPath] % OBWindows.minutesPerDay
                return midnight.addingTimeInterval(TimeInterval(minute * 60))
            },
            set: { date in
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                viewModel.updateOBWindows(for: payPeriodID) {
                    $0[keyPath: keyPath] += minute - $0[keyPath: keyPath] % OBWindows.minutesPerDay
                }
            }
        )
    }

    /// Days after Monday, keeping the time of day.
    private func dayBinding(_ keyPath: WritableKeyPath<OBWindows, Int>) -> Binding<Int> {
        Binding(
            get: { windows[keyPath: keyPath] / OBWindows.minutesPerDay },
            set: { day in
                viewModel.updateOBWindows(for: payPeriodID) {
                    $0[keyPath: keyPath] = day * OBWindows.minutesPerDay + $0[keyPath: keyPath] % OBWindows.minutesPerDay
                }
            }
        )
    }
}

extension OBWindows {
    /// For example "18:00-24:00", or a note that the type is unused.
    func timeRange(for type: ShiftType) -> String {
        guard let window = weekdayWindow(for: type) else {
            return String(localized: "Används inte")
        }
        guard window.start != window.end else { return String(localized: "Hela dygnet") }
        return "\(Self.time(window.start))-\(Self.time(window.end))"
    }

    var weekendDescription: String {
        guard weekendStart != Self.standard.weekendStart || weekendEnd != Self.standard.weekendEnd else {
            return String(localized: "Lördag och söndag")
        }
        let startDay = weekendStart < 5 * Self.minutesPerDay
            ? String(localized: "Fredag")
            : String(localized: "Lördag")
        let endDay = weekendEnd < Self.minutesPerWeek
            ? String(localized: "Söndag")
            : String(localized: "Måndag")
        return "\(startDay) \(Self.time(weekendStart % Self.minutesPerDay)) - \(endDay) \(Self.time(weekendEnd % Self.minutesPerDay))"
    }

    func description(for type: ShiftType) -> String {
        switch type {
        case .day, .evening, .night:
            weekdayWindow(for: type) == nil
                ? timeRange(for: type)
                : String(localized: "Vardagar \(timeRange(for: type))")
        case .weekend: weekendDescription
        case .holiday: String(localized: "Trettondagen, 1 maj, Kristi himmelsfärd, nationaldagen, alla helgons dag")
        case .holidayMajor: String(localized: "Påsk, pingst, midsommar, jul och nyår")
        }
    }

    private static func time(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}
