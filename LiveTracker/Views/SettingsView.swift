import SwiftUI

struct SettingsView: View {
    @Bindable var viewModel: SettingsViewModel
    var earningsViewModel: EarningsViewModel

    var body: some View {
        let calendarSync = earningsViewModel.calendarSync

        Form {
            Section {
                if let payPeriodID = viewModel.currentPayPeriodID {
                    PaySettingsRows(viewModel: viewModel, payPeriodID: payPeriodID)
                }
                NavigationLink {
                    PayHistoryView(viewModel: viewModel)
                } label: {
                    Label("Lönehistorik", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                }
                .accessibilityIdentifier("settings.payHistory")
            }

            Section {
                NavigationLink {
                    CalendarSettingsView(earningsViewModel: earningsViewModel)
                } label: {
                    LabeledContent {
                        Text(calendarValue(calendarSync))
                            .foregroundStyle(calendarNeedsAttention(calendarSync) ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    } label: {
                        Label("Kalender", systemImage: "calendar")
                    }
                }
                .accessibilityIdentifier("settings.calendar")
            }

            Section {
                Toggle(isOn: $viewModel.showEarned) {
                    Label("Visa belopp", systemImage: viewModel.showEarned ? "eye" : "eye.slash")
                }
            } header: {
                Text("Integritet")
            } footer: {
                Text("Stäng av för att dölja alla belopp i appen, till exempel när någon tittar på skärmen.")
            }
        }
        .accessibilityIdentifier("settings.list")
        .navigationTitle("Inställningar")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            calendarSync.refreshAuthorizationState()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            calendarSync.refreshAuthorizationState()
        }
        .alert("Inställningsproblem", isPresented: Binding(
            get: { viewModel.persistenceError != nil || viewModel.periodErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.persistenceError = nil
                    viewModel.periodErrorMessage = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.persistenceError ?? viewModel.periodErrorMessage ?? "")
        }
    }

    private func calendarValue(_ sync: CalendarSyncCoordinator) -> String {
        guard sync.state == .connected else { return sync.state.title }
        return sync.needsCalendarChoice
            ? String(localized: "Välj")
            : sync.selectedCalendarTitle ?? sync.state.title
    }

    private func calendarNeedsAttention(_ sync: CalendarSyncCoordinator) -> Bool {
        switch sync.state {
        case .denied, .failed: true
        case .connected: sync.needsCalendarChoice
        case .disconnected, .syncing: false
        }
    }
}
