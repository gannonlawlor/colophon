import CWAClient
import LibraryStore
import LibrarySync
import SwiftUI

/// One section per custom column, with a control for its type. Shown only when the server has
/// custom columns; values save with the other fields through the same pipeline.
struct CustomColumnSections: View {
    @Bindable var model: MetadataEditorViewModel
    @Environment(AppModel.self) private var app

    var body: some View {
        let errors = model.columnErrors
        ForEach(model.columns) { column in
            CustomColumnSection(model: model, column: column, error: errors[column.key])
        }
        .task(id: model.columns.map(\.key)) { loadSuggestions() }
    }

    private func loadSuggestions() {
        var suggestions: [String: [FacetValue]] = [:]
        for column in model.columns where column.kind == .text {
            suggestions[column.key] = (try? app.store.customColumnValues(key: column.key, multiple: column.isMultiple)) ?? []
        }
        model.columnSuggestions = suggestions
    }
}

private struct CustomColumnSection: View {
    @Bindable var model: MetadataEditorViewModel
    let column: EditableColumn
    let error: String?

    private var identifier: String { "editor.column.\(column.definition.number ?? 0)" }

    private var value: Binding<String> {
        Binding(get: { model.columnValue(column) }, set: { model.setColumnValue($0, for: column) })
    }

    var body: some View {
        switch column.kind {
        case .text where column.isMultiple:
            NameListSection(
                title: column.label, addPrompt: "Add \(column.label.lowercased())",
                items: Binding(get: { CustomColumnRules.items(value.wrappedValue) },
                               set: { value.wrappedValue = CustomColumnRules.listingValue(items: $0) }),
                values: model.columnSuggestions[column.key] ?? [], reorderable: false, identifier: "column.\(column.definition.number ?? 0)",
                onAdd: add, footer: footer
            )
        default:
            Section {
                control
            } header: {
                Text(column.label)
            } footer: {
                footer
            }
        }
    }

    private func add(_ item: String) {
        let canonical = NameMatching.canonical(item, in: model.columnSuggestions[column.key] ?? [])
        var items = CustomColumnRules.items(value.wrappedValue)
        guard !canonical.isEmpty, !items.contains(where: { $0.lowercased() == canonical.lowercased() }) else { return }
        items.append(canonical)
        value.wrappedValue = CustomColumnRules.listingValue(items: items)
    }

    @ViewBuilder private var control: some View {
        switch column.kind {
        case .enumeration(let options):
            Picker(column.label, selection: value) {
                Text("None").tag("")
                ForEach(options, id: \.self) { Text($0).tag($0) }
                // A stored value outside the options stays visible (it is kept unless changed).
                if !value.wrappedValue.isEmpty, !options.contains(value.wrappedValue) {
                    Text(value.wrappedValue).tag(value.wrappedValue)
                }
            }
            .accessibilityIdentifier(identifier)
        case .bool:
            Picker(column.label, selection: Binding(
                get: { CustomColumnRules.boolValue(value.wrappedValue).map { $0 ? "True" : "False" } ?? "" },
                set: { value.wrappedValue = $0 }
            )) {
                Text("Not Set").tag("")
                Text("Yes").tag("True")
                Text("No").tag("False")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(identifier)
        case .integer:
            TextField("Whole number", text: value)
                .keyboardType(.numberPad)
                .accessibilityIdentifier(identifier)
        case .decimal:
            TextField("Number", text: Binding(
                get: { value.wrappedValue },
                set: { value.wrappedValue = $0.replacingOccurrences(of: ",", with: ".") }
            ))
            .keyboardType(.decimalPad)
            .accessibilityIdentifier(identifier)
        case .rating:
            RatingEditor(rating: Binding(
                get: { Int(value.wrappedValue).flatMap { $0 > 0 ? $0 : nil } },
                set: { value.wrappedValue = $0.map(String.init) ?? "" }
            ), identifier: identifier, label: column.label)
        case .date:
            ColumnDateRow(label: column.label, value: value, identifier: identifier)
        case .comments:
            TextEditor(text: value)
                .frame(minHeight: 100)
                .font(.system(.footnote, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityLabel(column.label)
                .accessibilityIdentifier(identifier)
        case .text:
            SingleNameField(prompt: column.label, text: value, values: model.columnSuggestions[column.key] ?? [],
                            identifier: identifier, onCommit: {})
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    .accessibilityIdentifier("editor.columnError")
            }
            switch model.state(of: column) {
            case .pending?, .saving?:
                Label("Saving \(column.label)…", systemImage: "arrow.up.circle")
            case .saved?:
                Label("\(column.label) saved", systemImage: "checkmark.circle").foregroundStyle(.green)
            case .failed(let message)?:
                Label("\(column.label) not saved: \(message)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("editor.fieldError")
            case nil:
                EmptyView()
            }
            if column.kind == .comments {
                Text("HTML. The server removes tags it does not allow.")
            } else if column.kind == .text, column.isMultiple {
                Text("Several values; each is shared with other books that have it.")
            }
        }
        .font(.footnote)
    }
}

/// A date column: a date picker, or "Not set".
private struct ColumnDateRow: View {
    let label: String
    @Binding var value: String
    let identifier: String

    var body: some View {
        if let date = PublicationDate(formValue: value) {
            DatePicker(label, selection: Binding(
                get: { date.date },
                set: { value = PublicationDate(date: $0).formValue }
            ), displayedComponents: .date)
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0) ?? .gmt)
            .accessibilityIdentifier(identifier)
            Button("Clear \(label)", role: .destructive) { value = "" }
                .accessibilityIdentifier(identifier + ".clear")
        } else {
            Button("Add \(label)") { value = PublicationDate(date: Date()).formValue }
                .accessibilityIdentifier(identifier + ".add")
        }
    }
}
