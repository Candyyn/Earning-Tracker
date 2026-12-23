import SwiftUI

/// Which calendar shifts sync with, and the state of the sync.
struct CalendarSettingsView: View {
    var earningsViewModel: EarningsViewModel
    @State private var errorMessage: String?
    @State private var isConfirmingDisconnect = false

    var body: some View {
        let calendarSync = earningsViewModel.calendarSync

        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 8) {
                        if calendarSync.state == .syncing {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(calendarSync.state.title)
                    }
                } label: {
                    Label("Kalendersynk", systemImage: calendarSync.state.systemImage)
                }

                switch calendarSync.state {
                case .disconnected:
                    Button("Anslut kalender", systemImage: "calendar.badge.plus") {
                        run { try await earningsViewModel.connectCalendar() }
                    }
                case .denied:
                    Button("Öppna Inställningar", systemImage: "gear") {
                        openSystemSettings()
                    }
                case .connected, .failed:
                    NavigationLink {
                        CalendarPickerView(earningsViewModel: earningsViewModel)
                    } label: {
                        LabeledContent {
                            Text(calendarSync.selectedCalendarTitle ?? String(localized: "Välj"))
                                .foregroundStyle(calendarSync.needsCalendarChoice ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        } label: {
                            Label("Kalender", systemImage: "calendar")
                        }
                    }
                    .accessibilityIdentifier("settings.chooseCalendar")
                    Button("Synka nu", systemImage: "arrow.trianglehead.2.clockwise.rotate.90") {
                        run { try await earningsViewModel.synchronizeCalendarIfEnabled() }
                    }
                    .disabled(calendarSync.needsCalendarChoice)
                case .syncing:
                    EmptyView()
                }
            } footer: {
                if calendarSync.needsCalendarChoice {
                    Text("Välj vilken kalender dina pass ska synkas med.")
                } else {
                    Text("Passen synkas med en kalender i iCloud, så de finns på alla dina enheter. Ändringar i kalendern läses in i appen.")
                }
            }

            if canDisconnect(calendarSync.state) {
                Section {
                    Button("Koppla från kalender", role: .destructive) {
                        isConfirmingDisconnect = true
                    }
                    .confirmationDialog(
                        "Koppla från kalender?",
                        isPresented: $isConfirmingDisconnect,
                        titleVisibility: .visible
                    ) {
                        Button("Koppla från", role: .destructive) { calendarSync.disconnect() }
                        Button("Avbryt", role: .cancel) {}
                    } message: {
                        Text("Passen finns kvar både i appen och i kalendern, men ändringar synkas inte längre.")
                    }
                }
            }
        }
        .navigationTitle("Kalender")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Kalenderproblem", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func canDisconnect(_ state: CalendarSyncState) -> Bool {
        switch state {
        case .connected, .failed: true
        case .disconnected, .denied, .syncing: false
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
