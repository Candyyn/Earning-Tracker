import SwiftData
import SwiftUI

struct ShiftView: View {
    var viewModel: EarningsViewModel
    let requestedLink: ShiftDeepLink?

    @Query(sort: \Shift.start, order: .forward) private var allShifts: [Shift]
    @State private var editor: ShiftEditorViewModel
    @State private var pendingDeletion: Shift?

    init(viewModel: EarningsViewModel, requestedLink: ShiftDeepLink? = nil) {
        self.viewModel = viewModel
        self.requestedLink = requestedLink
        _editor = State(initialValue: ShiftEditorViewModel(earningsViewModel: viewModel))
    }

    var body: some View {
        @Bindable var editor = editor
        // Computed once per render: each of these walks every shift in the month.
        let month = monthInterval
        let monthShifts = filteredShifts(in: month)
        let hours = viewModel.workedHoursByType(for: monthShifts, within: month)

        List {
            // Sync works in the background and only shows up when it cannot.
            if viewModel.calendarSync.isEnabled, viewModel.calendarSync.needsAttention {
                Section {
                    NavigationLink {
                        CalendarSettingsView(earningsViewModel: viewModel)
                    } label: {
                        Label {
                            Text(viewModel.calendarSync.needsCalendarChoice
                                ? String(localized: "Välj kalender för dina pass")
                                : viewModel.calendarSync.state.title)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                    }
                    .accessibilityIdentifier("shifts.calendarProblem")
                }
            }

            Section {
                MonthNavigator(
                    selectedMonth: editor.selectedMonth,
                    onPrevious: { editor.changeMonth(by: -1) },
                    onNext: { editor.changeMonth(by: 1) }
                )
            }

            if monthShifts.isEmpty {
                Section {
                    VStack(spacing: 14) {
                        Image(systemName: "calendar.badge.plus")
                            .font(.system(.largeTitle, design: .rounded))
                            .foregroundStyle(.secondary)

                        Text("Inga pass")
                            .font(.title2.bold())

                        Text("Lägg till ett pass för att börja följa månaden.")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)

                        Button {
                            editor.presentNewShift(in: editor.selectedMonth)
                        } label: {
                            Label("Lägg till pass", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(.accentColor)
                        .controlSize(.regular)
                        .accessibilityIdentifier("shifts.empty.add")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowInsets(EdgeInsets())
                }
            } else {
                let earnings = month.map { viewModel.expectedEarnings(for: monthShifts, in: $0) } ?? 0
                Section {
                    NavigationLink {
                        MonthSummaryView(
                            month: editor.selectedMonth,
                            shiftCount: monthShifts.count,
                            hours: hours.total,
                            earnings: earnings,
                            breakdown: breakdown(for: monthShifts, hours: hours)
                        )
                    } label: {
                        MonthSummaryRow(shiftCount: monthShifts.count, hours: hours.total, earnings: earnings)
                    }
                    .accessibilityIdentifier("shifts.summary")
                }

                ForEach(grouped(monthShifts), id: \.day) { group in
                    Section {
                        ForEach(group.shifts) { shift in
                            ShiftRow(
                                shift: shift,
                                shiftType: viewModel.dominantType(for: shift),
                                earnings: viewModel.earningsForFullShift(shift)
                            ) {
                                editor.edit(shift)
                            }
                                .accessibilityIdentifier("shifts.row")
                                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                    Button("Redigera", systemImage: "pencil") {
                                        editor.edit(shift)
                                    }
                                    .tint(.blue)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button("Ta bort", systemImage: "trash", role: .destructive) {
                                        pendingDeletion = shift
                                    }
                                }
                        }
                    } header: {
                        Text(group.day, format: SwedishMarket.dateFormat().weekday(.wide).month(.abbreviated).day())
                    }
                }
            }
        }
        .accessibilityIdentifier("shifts.list")
        .navigationTitle("Arbetspass")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editor.presentNewShift(in: editor.selectedMonth)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Lägg till pass")
                .accessibilityIdentifier("shifts.add")
            }
        }
        .sheet(isPresented: $editor.isEditorPresented) {
            ShiftEditorSheet(editor: editor)
                .presentationDetents([.large])
                .interactiveDismissDisabled(editor.isDirty || editor.isSaving)
        }
        .task(id: requestedLink) {
            if openRequestedShift() { return }
            await editor.synchronizeCalendarIfEnabled(
                referenceDate: requestedLink?.referenceDate
            )
            await Task.yield()
            if requestedLink != nil, !openRequestedShift() {
                editor.errorMessage = String(localized: "Arbetspasset från kalenderlänken kunde inte hittas.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            Task {
                await editor.synchronizeCalendarIfEnabled()
            }
        }
        .confirmationDialog(
            "Ta bort pass?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { shift in
            Button("Ta bort pass", role: .destructive) {
                pendingDeletion = nil
                Task { await editor.delete([shift]) }
            }
            Button("Avbryt", role: .cancel) {}
        } message: { _ in
            Text("Passet tas bort från LiveTracker och, när kalendern är ansluten, från Kalender.")
        }
        .alert("Passproblem", isPresented: Binding(
            get: { editor.errorMessage != nil && !editor.isEditorPresented },
            set: { if !$0 { editor.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editor.errorMessage ?? "")
        }
    }
}

private extension ShiftView {
    @discardableResult
    func openRequestedShift() -> Bool {
        guard let requestedLink,
              let shift = allShifts.first(where: { $0.id == requestedLink.shiftID }) else {
            return false
        }
        editor.edit(shift)
        return true
    }

    var monthInterval: DateInterval? {
        SwedishMarket.calendar.dateInterval(of: .month, for: editor.selectedMonth)
    }

    /// Shifts with any time in the month. A night shift crossing into the
    /// next month shows in both, and the totals count only each month's hours.
    func filteredShifts(in month: DateInterval?) -> [Shift] {
        guard let month else { return [] }
        return allShifts.filter { $0.end > month.start && $0.start < month.end }
    }

    func grouped(_ shifts: [Shift]) -> [(day: Date, shifts: [Shift])] {
        Dictionary(grouping: shifts) { SwedishMarket.calendar.startOfDay(for: $0.start) }
            .map { (day: $0.key, shifts: $0.value.sorted { $0.start < $1.start }) }
            .sorted { $0.day < $1.day }
    }

    func breakdown(for shifts: [Shift], hours hoursByType: HoursByShiftType) -> [ShiftTypeBreakdown] {
        let shiftCounts = Dictionary(grouping: shifts) {
            viewModel.dominantType(for: $0)
        }.mapValues { $0.count }

        return ShiftType.allCases.compactMap { type in
            let hours = hoursByType.hours(for: type)
            let shiftCount = shiftCounts[type, default: 0]
            guard hours > 0 || shiftCount > 0 else { return nil }
            return ShiftTypeBreakdown(type: type, shiftCount: shiftCount, hours: hours)
        }
    }
}

private struct MonthNavigator: View {
    let selectedMonth: Date
    let onPrevious: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack {
            Button(action: onPrevious) {
                Image(systemName: "chevron.left")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Föregående månad")
            .accessibilityIdentifier("shifts.previousMonth")
            .buttonStyle(.borderless)

            Spacer()

            Text(selectedMonth, format: SwedishMarket.dateFormat().month(.wide).year())
                .font(.headline)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            Spacer()

            Button(action: onNext) {
                Image(systemName: "chevron.right")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Nästa månad")
            .accessibilityIdentifier("shifts.nextMonth")
            .buttonStyle(.borderless)
        }
    }
}

extension HoursByShiftType {
    func hours(for type: ShiftType) -> Double {
        switch type {
        case .day: day
        case .evening: evening
        case .night: night
        case .weekend: weekend
        case .holiday: holiday
        case .holidayMajor: holidayMajor
        }
    }
}

private struct ShiftRow: View {
    let shift: Shift
    let shiftType: ShiftType
    let earnings: Decimal
    let onEdit: () -> Void
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: onEdit) {
            content
        }
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Öppnar passet för redigering.")
    }

    private var content: some View {
        // Side by side there is no room for the largest text sizes.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Image(systemName: shiftType.systemImage)
                .foregroundStyle(shiftType.tint)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(timeRange)
                    .font(.body.weight(.medium))
                    .monospacedDigit()
                Text(details)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }

            Text(SwedishMarket.currencyWithOre(earnings))
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .privacySensitive()
        }
        .foregroundStyle(.primary)
        .padding(.vertical, 3)
    }

    private var details: String {
        var parts = [durationText, shiftType.displayName]
        if shift.breakStart != nil {
            parts.append(shift.breakPaid ? String(localized: "Betald rast") : String(localized: "Rast"))
        }
        return parts.joined(separator: " • ")
    }

    private var timeRange: String {
        let format = SwedishMarket.dateFormat(locale: SwedishMarket.locale).hour().minute()
        return "\(shift.start.formatted(format)) - \(shift.end.formatted(format))"
    }

    private var durationText: String {
        let unpaidBreak: TimeInterval = if let start = shift.breakStart, let end = shift.breakEnd, !shift.breakPaid {
            end.timeIntervalSince(start)
        } else {
            0.0
        }
        let hours = max(0, shift.end.timeIntervalSince(shift.start) - unpaidBreak) / 3600
        return SwedishMarket.hours(hours)
    }

    /// Leaves the amount out when amounts are hidden, so VoiceOver does not
    /// read what the screen hides.
    private var accessibilityText: String {
        let base = "\(timeRange), \(durationText), \(shiftType.displayName)"
        return redactionReasons.contains(.privacy)
            ? base
            : "\(base), \(SwedishMarket.currencyWithOre(earnings))"
    }
}

extension ShiftType {
    var systemImage: String {
        switch self {
        case .day: "sun.max"
        case .evening: "sunset"
        case .night: "moon.stars"
        case .weekend: "calendar"
        case .holiday: "flag"
        case .holidayMajor: "star"
        }
    }

    var tint: Color {
        switch self {
        case .day: .yellow
        case .evening: .orange
        case .night: .blue
        case .weekend: .teal
        case .holiday: .red
        case .holidayMajor: .purple
        }
    }
}
