import SwiftData
import SwiftUI
import UIKit

/// Picks the days that get the shift being added.
struct ShiftDaysView: View {
    let editor: ShiftEditorViewModel
    @Query private var shifts: [Shift]

    var body: some View {
        List {
            Section {
                DayCalendar(
                    days: editor.days,
                    markedDays: Set(shifts.map { SwedishMarket.calendar.startOfDay(for: $0.start) }),
                    onChange: { editor.selectDays($0) }
                )
            } footer: {
                Text("En prick visar dagar som redan har pass.")
            }

            Section {
                Button("Samma dagar veckan efter", systemImage: "repeat") {
                    editor.repeatLastWeek()
                }
                .disabled(editor.days.isEmpty)
                .accessibilityIdentifier("shiftDays.repeat")
            } footer: {
                Text("Kopierar dagarna i den sista valda veckan till veckan efter. Tryck igen för fler veckor.")
            }
        }
        .navigationTitle(editor.hasSeveralDays ? "\(editor.days.count) dagar" : "Välj dagar")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Rensa") { editor.selectDays([]) }
                    .disabled(editor.days.isEmpty)
                    .accessibilityIdentifier("shiftDays.clear")
            }
        }
    }
}

/// UIKit's calendar, since `MultiDatePicker` can neither mark days nor open
/// on another month than the current one.
private struct DayCalendar: UIViewRepresentable {
    let days: Set<Date>
    let markedDays: Set<Date>
    let onChange: (Set<Date>) -> Void

    private static let calendar = SwedishMarket.calendar

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UICalendarView {
        let view = UICalendarView()
        view.calendar = Self.calendar
        view.timeZone = SwedishMarket.timeZone
        view.locale = .autoupdatingCurrent
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let selection = UICalendarSelectionMultiDate(delegate: context.coordinator)
        selection.setSelectedDates(days.map(Self.components), animated: false)
        view.selectionBehavior = selection
        if let first = days.min() {
            view.setVisibleDateComponents(Self.components(first), animated: false)
        }
        return view
    }

    func updateUIView(_ view: UICalendarView, context: Context) {
        context.coordinator.parent = self
        guard let selection = view.selectionBehavior as? UICalendarSelectionMultiDate,
              Self.dates(selection) != days else { return }
        // Changed by a button and not by a tap in the calendar: show it.
        selection.setSelectedDates(days.map(Self.components), animated: true)
        if let last = days.max() {
            view.setVisibleDateComponents(Self.components(last), animated: true)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UICalendarView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let size = uiView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return CGSize(width: width, height: size.height)
    }

    private static func components(_ date: Date) -> DateComponents {
        calendar.dateComponents([.calendar, .era, .year, .month, .day], from: date)
    }

    private static func dates(_ selection: UICalendarSelectionMultiDate) -> Set<Date> {
        Set(selection.selectedDates.compactMap(day))
    }

    private static func day(_ components: DateComponents) -> Date? {
        calendar.date(from: DateComponents(year: components.year, month: components.month, day: components.day))
    }

    final class Coordinator: NSObject, UICalendarViewDelegate, UICalendarSelectionMultiDateDelegate {
        var parent: DayCalendar

        init(_ parent: DayCalendar) {
            self.parent = parent
        }

        func calendarView(_ calendarView: UICalendarView, decorationFor dateComponents: DateComponents) -> UICalendarView.Decoration? {
            guard let day = DayCalendar.day(dateComponents), parent.markedDays.contains(day) else { return nil }
            return .default(color: .secondaryLabel, size: .small)
        }

        func multiDateSelection(_ selection: UICalendarSelectionMultiDate, didSelectDate dateComponents: DateComponents) {
            parent.onChange(DayCalendar.dates(selection))
        }

        func multiDateSelection(_ selection: UICalendarSelectionMultiDate, didDeselectDate dateComponents: DateComponents) {
            parent.onChange(DayCalendar.dates(selection))
        }
    }
}
