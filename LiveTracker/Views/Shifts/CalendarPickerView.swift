import SwiftUI

/// Lets the user choose which calendar holds their shifts.
struct CalendarPickerView: View {
    var earningsViewModel: EarningsViewModel

    @State private var calendars: [CalendarChoice] = []
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var pendingChoice: PendingChoice?

    private struct PendingChoice: Identifiable {
        let id = UUID()
        let identifier: String?
        let title: String
    }

    var body: some View {
        List {
            Section {
                ForEach(calendars) { calendar in
                    Button {
                        choose(identifier: calendar.id, title: calendar.title)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(calendar.title)
                                    .foregroundStyle(.primary)
                                Text(calendar.accountTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if calendar.id == earningsViewModel.calendarSync.selectedCalendarIdentifier {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityLabel("Vald")
                            }
                        }
                    }
                    .disabled(isWorking)
                }
            } header: {
                Text("Befintliga kalendrar")
            } footer: {
                Text("Alla händelser med klockslag i den valda kalendern räknas som arbetspass, men inte heldagshändelser. Välj en kalender som bara används för jobbet.")
            }

            Section {
                Button("Skapa ny kalender \"\(CalendarLocator.defaultCalendarTitle)\"", systemImage: "calendar.badge.plus") {
                    choose(identifier: nil, title: CalendarLocator.defaultCalendarTitle)
                }
                .disabled(isWorking)
            }
        }
        .overlay {
            if isWorking {
                ProgressView()
            }
        }
        .navigationTitle("Välj kalender")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog(
            "Byta kalender?",
            isPresented: Binding(
                get: { pendingChoice != nil },
                set: { if !$0 { pendingChoice = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingChoice
        ) { choice in
            Button("Använd \(choice.title)") {
                apply(choice)
            }
            Button("Avbryt", role: .cancel) {}
        } message: { _ in
            Text("Dina pass laddas upp till den nya kalendern. Händelser som redan finns där läses in som pass. Den gamla kalendern lämnas orörd.")
        }
        .alert("Kalenderproblem", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func load() async {
        do {
            calendars = try await earningsViewModel.calendarSync.availableCalendars()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func choose(identifier: String?, title: String) {
        let choice = PendingChoice(identifier: identifier, title: title)
        // Switching away from a calendar in use deserves a confirmation;
        // a first choice does not.
        if earningsViewModel.calendarSync.selectedCalendarIdentifier == nil {
            apply(choice)
        } else if identifier == nil || identifier != earningsViewModel.calendarSync.selectedCalendarIdentifier {
            pendingChoice = choice
        }
    }

    private func apply(_ choice: PendingChoice) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await earningsViewModel.selectCalendar(identifier: choice.identifier)
                await load()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
