import SwiftUI

/// The tax decisions the user has entered, newest first.
struct TaxAdjustmentsView: View {
    @Bindable var viewModel: SettingsViewModel
    @State private var editing: Edit?
    @State private var pendingDeletion: TaxAdjustment?

    private struct Edit: Identifiable {
        let id = UUID()
        let adjustment: TaxAdjustment?
    }

    var body: some View {
        List {
            if !viewModel.taxAdjustments.isEmpty {
                Section {
                    ForEach(viewModel.taxAdjustments.reversed()) { adjustment in
                        Button {
                            editing = Edit(adjustment: adjustment)
                        } label: {
                            TaxAdjustmentRow(adjustment: adjustment)
                        }
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("taxAdjustment.row")
                        .swipeActions {
                            Button("Ta bort", systemImage: "trash", role: .destructive) {
                                pendingDeletion = adjustment
                            }
                        }
                    }
                }
            }
            Section {
                Button("Lägg till beslut", systemImage: "plus") {
                    editing = Edit(adjustment: nil)
                }
                .accessibilityIdentifier("taxAdjustment.add")
            } footer: {
                Text("Har du fått ett beslut om jämkning från Skatteverket används procentsatsen i beslutet i stället för skattetabellen. Det gäller längst till årets slut. Sedan används skattetabellen igen, tills du lägger in ett nytt beslut.")
            }
        }
        .navigationTitle("Jämkning")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { edit in
            TaxAdjustmentSheet(viewModel: viewModel, adjustment: edit.adjustment)
        }
        .confirmationDialog(
            "Ta bort beslutet?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { adjustment in
            Button("Ta bort beslut", role: .destructive) {
                viewModel.removeTaxAdjustment(from: adjustment.firstMonth)
                pendingDeletion = nil
            }
            Button("Avbryt", role: .cancel) {}
        } message: { _ in
            Text("Skatten räknas om för månaderna som beslutet gällde.")
        }
    }
}

private struct TaxAdjustmentRow: View {
    let adjustment: TaxAdjustment

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(adjustment.rate.formattedTaxRate)
                    .font(.body.weight(.medium))
                Text(adjustment.formattedMonths)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if adjustment.applies(in: WorkMonth(containing: .now)) {
                Text("Gäller nu")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct TaxAdjustmentSheet: View {
    let viewModel: SettingsViewModel
    let adjustment: TaxAdjustment?
    @State private var percent: Decimal?
    @State private var month: WorkMonth
    @Environment(\.dismiss) private var dismiss

    init(viewModel: SettingsViewModel, adjustment: TaxAdjustment?) {
        self.viewModel = viewModel
        self.adjustment = adjustment
        _percent = State(initialValue: adjustment.map { $0.rate * 100 })
        _month = State(initialValue: adjustment?.firstMonth ?? WorkMonth(containing: .now))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Skatt enligt beslutet") {
                        HStack(spacing: 4) {
                            DecimalField(
                                String(localized: "Skatt enligt beslutet"),
                                value: $percent,
                                prompt: "0",
                                format: DecimalField.number()
                            )
                            .accessibilityIdentifier("taxAdjustment.percent")
                            Text("%")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    Picker("Gäller från", selection: $month) {
                        ForEach(years, id: \.self) { year in
                            Section(String(year)) {
                                ForEach(1...12, id: \.self) { number in
                                    let month = WorkMonth(year: year, month: number)
                                    Text(month.formatted).tag(month)
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("taxAdjustment.month")
                } footer: {
                    if isTaken {
                        Text("Det finns redan ett beslut från den månaden.")
                            .foregroundStyle(.red)
                    } else if let percent, !(0...100).contains(percent) {
                        Text("Skatten måste vara mellan 0 och 100 %.")
                            .foregroundStyle(.red)
                    } else {
                        Text("Välj den första månaden som får det nya skatteavdraget. Beslutet gäller till och med december \(String(month.year)), om du inte lägger in ett nyare.")
                    }
                }
            }
            .navigationTitle(adjustment == nil ? "Nytt beslut" : "Ändra beslut")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Avbryt") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Spara", action: save)
                        .disabled(!isValid)
                        .accessibilityIdentifier("taxAdjustment.save")
                }
            }
        }
    }

    private var years: [Int] {
        let current = WorkMonth(containing: .now).year
        return Set([current - 1, current, current + 1, month.year]).sorted()
    }

    private var isTaken: Bool {
        month != adjustment?.firstMonth && viewModel.taxAdjustments.contains { $0.firstMonth == month }
    }

    private var isValid: Bool {
        guard let percent else { return false }
        return (0...100).contains(percent) && !isTaken
    }

    private func save() {
        guard let percent else { return }
        viewModel.setTaxAdjustment(rate: percent / 100, from: month, replacing: adjustment?.firstMonth)
        dismiss()
    }
}

extension Decimal {
    /// A share such as 0.12 as "12 %".
    var formattedTaxRate: String {
        formatted(.percent.precision(.fractionLength(0...2)).locale(SwedishMarket.locale))
    }
}

extension WorkMonth {
    @MainActor var formatted: String {
        start.formatted(SwedishMarket.dateFormat().month(.wide).year())
    }
}

private extension TaxAdjustment {
    var formattedMonths: String {
        firstMonth == lastMonth ? firstMonth.formatted : "\(firstMonth.formatted) – \(lastMonth.formatted)"
    }
}
