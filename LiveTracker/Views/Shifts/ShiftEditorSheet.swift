import SwiftData
import SwiftUI

struct ShiftEditorSheet: View {
    @Bindable var editor: ShiftEditorViewModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if editor.hasSeveralDays {
                        DatePicker("Börjar", selection: Binding(
                            get: { editor.start },
                            set: { editor.setStart(timeOf: $0) }
                        ), displayedComponents: [.hourAndMinute])
                        DatePicker("Slutar", selection: Binding(
                            get: { editor.end },
                            set: { editor.setEnd(timeOf: $0) }
                        ), displayedComponents: [.hourAndMinute])
                    } else {
                        DatePicker("Börjar", selection: $editor.start, displayedComponents: [.date, .hourAndMinute])
                        DatePicker("Slutar", selection: $editor.end, displayedComponents: [.date, .hourAndMinute])
                    }
                    if !editor.isEditing {
                        NavigationLink {
                            ShiftDaysView(editor: editor)
                        } label: {
                            // An empty LabeledContent has no name in VoiceOver.
                            if editor.hasSeveralDays {
                                LabeledContent("Dagar") {
                                    Text("\(editor.days.count) dagar")
                                }
                            } else {
                                Text("Flera dagar")
                            }
                        }
                        .accessibilityIdentifier("shiftEditor.days")
                    }
                    Menu {
                        Button("Dag · 08:00-17:00") {
                            editor.applyPreset(startHour: 8, endHour: 17, breakStartHour: 12, breakEndHour: 13)
                        }
                        Button("Kväll · 16:00-23:00") {
                            editor.applyPreset(startHour: 16, endHour: 23, breakStartHour: nil, breakEndHour: nil)
                        }
                        Button("Natt · 22:00-07:00") {
                            editor.applyPreset(startHour: 22, endHour: 7, breakStartHour: nil, breakEndHour: nil)
                        }
                    } label: {
                        Label("Använd standardpass", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                    }
                } header: {
                    Text("Schema")
                } footer: {
                    if editor.hasSeveralDays {
                        VStack(alignment: .leading, spacing: 6) {
                            if editor.endsNextDay {
                                Text("Passen slutar dagen efter.")
                            }
                            let skipped = editor.skippedDays
                            if !skipped.isEmpty {
                                Text("Hoppas över, har redan ett pass då: \(dayList(skipped))")
                                    .accessibilityIdentifier("shiftEditor.skipped")
                            }
                        }
                    }
                }

                Section {
                    Toggle("Inkludera rast", isOn: $editor.includeBreak.animation())
                    if editor.includeBreak {
                        DatePicker("Börjar", selection: Binding(
                            get: { editor.breakStart },
                            set: { editor.setBreakStart(timeOf: $0) }
                        ), displayedComponents: [.hourAndMinute])
                        DatePicker("Slutar", selection: Binding(
                            get: { editor.breakEnd },
                            set: { editor.setBreakEnd(timeOf: $0) }
                        ), displayedComponents: [.hourAndMinute])
                        Toggle("Betald rast", isOn: $editor.breakPaid)
                    }
                } header: {
                    Text("Rast")
                } footer: {
                    Text(editor.breakPaid ? "Betald rast räknas som arbetstid." : "Obetald rast dras av från arbetstiden.")
                }

                if let validationMessage = editor.validationMessage {
                    Section {
                        Label(validationMessage, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                            .accessibilityLabel("Fel: \(validationMessage)")
                    }
                }
            }
            .disabled(editor.isSaving)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Avbryt") { editor.requestDismissal() }
                        .disabled(editor.isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editor.isEditing ? "Spara" : "Lägg till") {
                        Task { await editor.save() }
                    }
                        .disabled(!editor.isValid || editor.isSaving)
                        .accessibilityIdentifier("shiftEditor.save")
                }
            }
            .confirmationDialog("Kassera ändringar?", isPresented: $editor.isDiscardConfirmationPresented, titleVisibility: .visible) {
                Button("Kassera ändringar", role: .destructive) { editor.discardChanges() }
                Button("Fortsätt redigera", role: .cancel) {}
            } message: {
                Text("Osparade ändringar går förlorade.")
            }
        }
        // Here and not only on the list, which cannot show an alert while
        // this sheet covers it.
        .alert("Passproblem", isPresented: Binding(
            get: { editor.errorMessage != nil },
            set: { if !$0 { editor.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editor.errorMessage ?? "")
        }
    }

    private var title: String {
        if editor.isEditing { return String(localized: "Redigera pass") }
        let count = editor.newShiftCount
        return count > 1 ? String(localized: "\(count) nya pass") : String(localized: "Nytt pass")
    }

    private func dayList(_ days: [Date]) -> String {
        days.map { $0.formatted(SwedishMarket.dateFormat().day().month(.abbreviated)) }
            .formatted(.list(type: .and, width: .narrow))
    }
}
