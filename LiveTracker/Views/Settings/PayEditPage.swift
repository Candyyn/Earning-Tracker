import SwiftUI

/// A page that edits a copy of a pay period. Saving asks whether the change
/// is a correction or applies from a date, so a raise never changes what
/// earlier shifts earned by accident.
struct PayEditPage<Content: View>: View {
    let viewModel: SettingsViewModel
    let payPeriodID: UUID
    let title: LocalizedStringKey
    @ViewBuilder let content: (SettingsViewModel) -> Content

    @State private var draft: SettingsViewModel?
    @State private var isAskingWhen = false
    @State private var isChoosingDate = false
    @State private var isConfirmingDiscard = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let draft {
                content(draft)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .scrollDismissesKeyboard(.interactively)
        // A swipe would drop the changes without asking.
        .interactiveDismissDisabled()
        .onAppear {
            if draft == nil { draft = viewModel.makeDraft(of: payPeriodID) }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Avbryt") {
                    hasChanges ? (isConfirmingDiscard = true) : dismiss()
                }
                .accessibilityIdentifier("payEdit.cancel")
                .confirmationDialog("Kassera ändringar?", isPresented: $isConfirmingDiscard, titleVisibility: .visible) {
                    Button("Kassera ändringar", role: .destructive) { dismiss() }
                    Button("Fortsätt redigera", role: .cancel) {}
                } message: {
                    Text("Osparade ändringar går förlorade.")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Spara", action: save)
                .accessibilityIdentifier("payEdit.save")
                .confirmationDialog("När gäller ändringen?", isPresented: $isAskingWhen, titleVisibility: .visible) {
                    Button("Från ett datum…") { isChoosingDate = true }
                    Button("Rätta befintlig") { correct() }
                    Button("Avbryt", role: .cancel) {}
                } message: {
                    Text("Välj ett datum om något har ändrats, till exempel en ny lön. Rätta om uppgiften var fel från början. Då räknas alla pass i löneperioden om.")
                }
            }
        }
        .sheet(isPresented: $isChoosingDate) {
            if let edited, let period {
                ChangeDateSheet(period: period) { date in
                    viewModel.changePay(for: payPeriodID, to: edited, from: date)
                    dismiss()
                }
            }
        }
    }

    private var period: PaySettings? {
        viewModel.settings.first { $0.id == payPeriodID }
    }

    private var edited: PaySettings? {
        draft?.settings.first
    }

    private var hasChanges: Bool {
        guard let edited, let period else { return false }
        return !edited.hasSamePay(as: period)
    }

    private func save() {
        guard hasChanges else { return dismiss() }
        // Without shifts there is nothing an earlier rate has been used for.
        viewModel.hasShifts(in: payPeriodID) ? (isAskingWhen = true) : correct()
    }

    private func correct() {
        if let edited { viewModel.correctPay(for: payPeriodID, to: edited) }
        dismiss()
    }
}

private struct ChangeDateSheet: View {
    let period: PaySettings
    let onSave: (Date) -> Void
    @State private var date: Date
    @Environment(\.dismiss) private var dismiss

    init(period: PaySettings, onSave: @escaping (Date) -> Void) {
        self.period = period
        self.onSave = onSave
        // Pay usually changes at the start of a month.
        let month = WorkMonth(containing: .now).start
        _date = State(initialValue: min(max(month, period.selectableStarts.lowerBound), period.selectableStarts.upperBound))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Gäller från", selection: $date, in: period.selectableStarts, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                } footer: {
                    if period.hasOpenEnd {
                        Text("Pass från och med datumet räknas om. Tidigare pass ändras inte.")
                    } else {
                        Text("Pass från och med datumet räknas om, till och med \(period.formattedLastDay). Tidigare pass ändras inte.")
                    }
                }
            }
            .navigationTitle("Gäller från")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Avbryt") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Spara") {
                        dismiss()
                        onSave(date)
                    }
                    .accessibilityIdentifier("changeDate.save")
                }
            }
        }
    }
}

/// Adds a new wage from a date, such as an agreed raise.
struct NewWageSheet: View {
    let viewModel: SettingsViewModel
    @State private var draft: SettingsViewModel?
    @State private var date = WorkMonth(containing: .now).next.start
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Gäller från", selection: $date, in: viewModel.selectableWageStarts, displayedComponents: .date)
                } footer: {
                    if isTaken {
                        Text("En löneperiod börjar redan på det datumet.")
                            .foregroundStyle(.red)
                    } else {
                        Text("Skatt och OB-tillägg följer med från lönen innan och kan ändras efteråt.")
                    }
                }
                if let draft, let id = draft.settings.first?.id {
                    WageSettingsSection(viewModel: draft, payPeriodID: id)
                }
            }
            .navigationTitle("Ny lön")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Avbryt") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Spara", action: save)
                        .disabled(isTaken)
                        .accessibilityIdentifier("newWage.save")
                }
            }
        }
        .onAppear {
            if draft == nil, let id = viewModel.currentPayPeriodID { draft = viewModel.makeDraft(of: id) }
        }
    }

    private var isTaken: Bool {
        viewModel.hasPayPeriod(startingOn: date)
    }

    private func save() {
        guard let wage = draft?.settings.first else { return }
        viewModel.addWage(wage, from: date)
        dismiss()
    }
}
