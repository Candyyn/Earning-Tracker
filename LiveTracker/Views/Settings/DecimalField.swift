import SwiftUI

/// A number the user can type over. A text field with a value reformats the
/// text on every key and moves the cursor, so "192" could become 1 185,01 kr.
/// Here the text stays as typed, the value follows it, and formatting waits
/// until editing ends.
struct DecimalField: View {
    let title: String
    @Binding var value: Decimal?
    let format: (Decimal) -> String
    var prompt: String?

    @State private var text: String?
    @State private var selection: TextSelection?
    @State private var valueBeforeEditing: Decimal?
    @FocusState private var isFocused: Bool

    init(_ title: String, value: Binding<Decimal?>, prompt: String? = nil, format: @escaping (Decimal) -> String) {
        self.title = title
        _value = value
        self.prompt = prompt
        self.format = format
    }

    /// For a value that must exist: an empty field keeps the old value.
    init(_ title: String, value: Binding<Decimal>, format: @escaping (Decimal) -> String) {
        self.init(
            title,
            value: Binding<Decimal?>(
                get: { value.wrappedValue },
                set: { if let new = $0 { value.wrappedValue = new } }
            ),
            format: format
        )
    }

    var body: some View {
        TextField(
            title,
            text: Binding(
                get: { text ?? value.map(format) ?? "" },
                set: { if isFocused { edit($0) } }
            ),
            selection: $selection,
            prompt: prompt.map { Text($0) }
        )
        .multilineTextAlignment(.trailing)
        .keyboardType(.decimalPad)
        .focused($isFocused)
        .onChange(of: isFocused) { _, focused in
            focused ? beginEditing() : endEditing()
        }
    }

    private func beginEditing() {
        valueBeforeEditing = value
        let plain = value.map { $0.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) } ?? ""
        text = plain
        // The tap places the cursor after focus arrives, so select after it.
        Task {
            guard isFocused, text == plain, !plain.isEmpty else { return }
            selection = TextSelection(range: plain.startIndex..<plain.endIndex)
        }
    }

    private func edit(_ new: String) {
        guard new != text else { return }
        text = new
        if let number = Decimal(userInput: new) {
            value = number
        } else {
            // Cleared: leave no half-typed number behind.
            value = prompt == nil ? valueBeforeEditing : nil
        }
    }

    private func endEditing() {
        text = nil
        selection = nil
    }
}

extension DecimalField {
    static func number(maxFraction: Int = 2) -> (Decimal) -> String {
        { $0.formatted(.number.precision(.fractionLength(0...maxFraction))) }
    }

    static var kronor: (Decimal) -> String {
        { KronorInputStyle.kronorInput.format($0) }
    }
}
