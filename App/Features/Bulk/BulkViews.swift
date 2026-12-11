import LibraryStore
import LibrarySync
import SwiftUI

// MARK: - Action bar

/// The bar under a list in selection mode: how many are selected, Select All, and the actions.
struct BulkActionBar: View {
    let selection: BookSelection
    /// The list's ids, in order.
    let order: [Int]
    @Environment(AppModel.self) private var app
    @State private var input: BulkInput?
    @State private var confirming: BulkAction?
    /// Chosen in the input sheet; confirmed once the sheet has closed.
    @State private var chosen: BulkAction?
    @State private var sending = false

    var body: some View {
        let selected = selection.ordered(in: order)
        VStack(spacing: 8) {
            HStack {
                Text(selected.count == 1 ? "1 book selected" : "\(selected.count.formatted()) books selected")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("bulk.count")
                Spacer()
                Button(selection.isAllSelected(order) ? "Deselect All" : "Select All") {
                    if selection.isAllSelected(order) { selection.clear() } else { selection.selectAll(order) }
                }
                .accessibilityIdentifier("bulk.selectAll")
            }
            HStack(spacing: 10) {
                Menu {
                    actions(selected)
                } label: {
                    Label("Actions", systemImage: "ellipsis.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty || app.bulk.isRunning || app.writeBlockReason != nil)
                .accessibilityIdentifier("bulk.actions")
                Button("Done") { selection.end() }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("bulk.done")
            }
            .controlSize(.large)
            if let reason = app.writeBlockReason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            } else if app.bulk.isRunning {
                Text("Another bulk change is running.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .sheet(item: $input, onDismiss: {
            confirming = chosen
            chosen = nil
        }) { input in
            BulkInputSheet(input: input, count: selected.count) { action in
                chosen = action
                self.input = nil
            }
        }
        .confirmationDialog(confirming.map { confirmationTitle($0, count: selected.count) } ?? "",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { action in
            Button("\(action.title) — \(selected.count == 1 ? "1 Book" : "\(selected.count) Books")") {
                start(action, selected)
            }
            .accessibilityIdentifier("bulk.confirm")
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text(Self.explanation(action))
        }
        .sheet(isPresented: $sending, onDismiss: {
            confirming = chosen
            chosen = nil
        }) {
            SendToSheet(bookIDs: selected) { action in chosen = action }
        }
    }

    @ViewBuilder
    private func actions(_ selected: [Int]) -> some View {
        // First: the menu opens upwards from the bar, so the first items sit next to the button
        // and stay visible when the menu has to scroll.
        Section {
            Button { sending = true } label: { Label("Send To…", systemImage: "paperplane") }
                .accessibilityIdentifier("bulk.sendTo")
        }
        if app.mayEditBooks, app.editor != nil {
            Section("Metadata") {
                Button { input = .addTags } label: { Label("Add Tags…", systemImage: "tag") }
                    .accessibilityIdentifier("bulk.addTags")
                Button { input = .removeTags } label: { Label("Remove Tags…", systemImage: "tag.slash") }
                    .accessibilityIdentifier("bulk.removeTags")
                Button { input = .series } label: { Label("Set Series…", systemImage: "books.vertical") }
                Button { input = .author } label: { Label("Set Author…", systemImage: "person") }
                Button { input = .publisher } label: { Label("Set Publisher…", systemImage: "building.2") }
                Button { input = .language } label: { Label("Set Language…", systemImage: "globe") }
            }
        } else if let reason = app.unavailableReason(.edit) {
            Section("Metadata") {
                Text(reason)
                    .accessibilityIdentifier("bulk.editUnavailable")
            }
        }
        Section("Organise") {
            Button { input = .addToShelf } label: { Label("Add to Shelf…", systemImage: "square.stack") }
            Button { input = .removeFromShelf } label: { Label("Remove from Shelf…", systemImage: "minus.square") }
            Button { confirming = .setRead(true) } label: { Label("Mark as Read", systemImage: "checkmark.circle") }
            Button { confirming = .setRead(false) } label: { Label("Mark as Unread", systemImage: "circle") }
            Button { confirming = .setArchived(true) } label: { Label("Archive", systemImage: "archivebox") }
            Button { confirming = .setArchived(false) } label: { Label("Unarchive", systemImage: "tray.and.arrow.up") }
        }
    }

    private func confirmationTitle(_ action: BulkAction, count: Int) -> String {
        "\(action.title) for \(count == 1 ? "1 book" : "\(count.formatted()) books")?"
    }

    /// Exactly what will change, for the confirmation.
    static func explanation(_ action: BulkAction) -> String {
        let perBook = "Each book is read fresh from the server, changed, and checked afterwards. Books that fail do not stop the others."
        switch action {
        case .addTags:
            return "The tags are added to each book’s existing tags; nothing else changes. Books that already have them are left alone. Books with a comma inside a tag are skipped, because the server would split that tag. \(perBook)"
        case .removeTags:
            return "Only these tags are removed; other tags stay. Books with a comma inside a tag are skipped, because the server would split that tag. \(perBook)"
        case .setSeries(_, let from):
            return (from == nil
                    ? "Replaces each book’s series. Books keep their series number."
                    : "Replaces each book’s series and numbers the books in the order shown.") + " " + perBook
        case .setAuthor:
            return "Replaces all authors of each book with this one. \(perBook)"
        case .setPublisher:
            return "Replaces each book’s publisher. \(perBook)"
        case .setLanguage:
            return "Replaces each book’s languages with this one. \(perBook)"
        case .addToShelf, .removeFromShelf:
            return "Books are changed one at a time and the shelf is checked after each."
        case .setRead, .setArchived:
            return "For your account only. Books already in that state are left alone; each change is checked."
        case .sendToEReader:
            return "The server e-mails each book to your e-reader address, one at a time, in the best format it offers (EPUB first). Each book is sent once; Recent Sends shows when the server has sent or failed to send it."
        }
    }

    private func start(_ action: BulkAction, _ ids: [Int]) {
        let titles = Dictionary(((try? app.store.books(ids: ids)) ?? []).map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        app.bulk.start(action, bookIDs: ids, titles: titles)
        selection.end()
    }
}

// MARK: - Inputs

enum BulkInput: String, Identifiable {
    case addTags, removeTags, series, author, publisher, language, addToShelf, removeFromShelf
    var id: String { rawValue }

    var title: String {
        switch self {
        case .addTags: "Add Tags"
        case .removeTags: "Remove Tags"
        case .series: "Set Series"
        case .author: "Set Author"
        case .publisher: "Set Publisher"
        case .language: "Set Language"
        case .addToShelf: "Add to Shelf"
        case .removeFromShelf: "Remove from Shelf"
        }
    }
}

/// Asks for the value of a bulk action, with the library's existing names as suggestions.
struct BulkInputSheet: View {
    let input: BulkInput
    let count: Int
    let onChoose: (BulkAction) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var names: [String] = []
    @State private var numbers = false
    @State private var startNumber = "1"
    @State private var values: [FacetValue] = []
    @State private var shelves: [ShelfSummary] = []
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                switch input {
                case .addTags, .removeTags: tagInput
                case .series: seriesInput
                case .author, .publisher: nameInput
                case .language: languageInput
                case .addToShelf, .removeFromShelf: shelfInput
                }
            }
            .navigationTitle(input.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if let action {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Next") { onChoose(action) }
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("bulk.next")
                    }
                }
            }
            .onAppear(perform: loadValues)
        }
        .presentationDetents([.medium, .large])
    }

    /// The action the input describes so far (`nil` until it is complete).
    private var action: BulkAction? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch input {
        case .addTags, .removeTags:
            var all = names
            if !typed.isEmpty { all.append(canonical(typed)) }
            guard !all.isEmpty else { return nil }
            return input == .addTags ? .addTags(all) : .removeTags(all)
        case .series:
            guard !typed.isEmpty else { return nil }
            let start = Double(startNumber.replacingOccurrences(of: ",", with: "."))
            if numbers, start == nil { return nil }
            return .setSeries(canonical(typed), numberFrom: numbers ? start : nil)
        case .author:
            return typed.isEmpty ? nil : .setAuthor(canonical(typed))
        case .publisher:
            return typed.isEmpty ? nil : .setPublisher(canonical(typed))
        case .language:
            return typed.isEmpty ? nil : .setLanguage(typed)
        case .addToShelf, .removeFromShelf:
            return nil // chosen by tapping a shelf
        }
    }

    /// The library's spelling of a name that differs only in case or spacing (so nothing is renamed).
    private func canonical(_ name: String) -> String { NameMatching.canonical(name, in: values) }

    private var tagInput: some View {
        Section {
            ForEach(names, id: \.self) { name in Text(name) }
                .onDelete { names.remove(atOffsets: $0) }
            TextField(input == .addTags ? "Tag to add" : "Tag to remove", text: $text)
                .focused($focused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.next)
                .onSubmit(addTyped)
                .accessibilityIdentifier("bulk.tagEntry")
            suggestions
        } footer: {
            Text("For \(count == 1 ? "1 book" : "\(count) books"). Existing tags are suggested; a tag that differs only in case uses the existing spelling.")
        }
    }

    private var seriesInput: some View {
        Section {
            TextField("Series", text: $text)
                .autocorrectionDisabled()
                .accessibilityIdentifier("bulk.nameEntry")
            suggestions
            Toggle("Number in the Order Shown", isOn: $numbers)
            if numbers {
                LabeledContent("Start At") {
                    TextField("1", text: $startNumber).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
            }
        }
    }

    private var nameInput: some View {
        Section {
            TextField(input == .author ? "Author" : "Publisher", text: $text)
                .autocorrectionDisabled()
                .accessibilityIdentifier("bulk.nameEntry")
            suggestions
        } footer: {
            if input == .author { Text("Replaces every author of each book.") }
        }
    }

    private var languageInput: some View {
        Section {
            ForEach(EditorVocabulary.load(from: app.store).languageChoices, id: \.self) { name in
                Button {
                    text = name
                } label: {
                    HStack {
                        Text(name).foregroundStyle(Color.primary)
                        Spacer()
                        if text == name { Image(systemName: "checkmark") }
                    }
                }
            }
        }
    }

    private var shelfInput: some View {
        Section {
            ForEach(shelves) { shelf in
                Button {
                    onChoose(input == .addToShelf ? .addToShelf(serverID: shelf.serverID, name: shelf.name)
                                                  : .removeFromShelf(serverID: shelf.serverID, name: shelf.name))
                } label: {
                    Label(shelf.name, systemImage: shelf.isPublic ? "person.2" : "square.stack")
                }
                .accessibilityIdentifier("bulk.shelf")
            }
        } footer: {
            Text(shelves.isEmpty ? "No shelves this account can change." : "Only shelves this account can change are listed.")
        }
    }

    @ViewBuilder
    private var suggestions: some View {
        let rows = NameMatching.suggestions(for: text, in: values, excluding: names, limit: 5).filter { $0.kind != .create }
        ForEach(rows) { row in
            Button {
                if input == .addTags || input == .removeTags {
                    names.append(row.name)
                    text = ""
                } else {
                    text = row.name
                }
            } label: {
                HStack {
                    Text(row.name).foregroundStyle(Color.primary)
                    Spacer()
                    if case .existing(let count) = row.kind { Text(count.formatted()).foregroundStyle(.secondary).monospacedDigit() }
                }
            }
            .accessibilityIdentifier("bulk.suggestion")
        }
    }

    private func addTyped() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        let name = canonical(typed)
        if !names.contains(where: { $0.lowercased() == name.lowercased() }) { names.append(name) }
        text = ""
        focused = true
    }

    private func loadValues() {
        let vocabulary = EditorVocabulary.load(from: app.store)
        switch input {
        case .addTags, .removeTags: values = vocabulary.tags
        case .series: values = vocabulary.series
        case .author: values = vocabulary.authors
        case .publisher: values = vocabulary.publishers
        case .language: values = vocabulary.languages
        case .addToShelf, .removeFromShelf:
            shelves = ((try? app.store.shelves()) ?? []).filter { app.mayModify($0) }
        }
        focused = true
    }
}

// MARK: - Job sheet

/// Progress and the result of the bulk job in `BulkJobCenter.presented`. Attach once at the root.
struct BulkJobPresentation: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        @Bindable var center = app.bulk
        content.sheet(item: $center.presented, onDismiss: {}) { record in
            BulkJobSheet(id: record.id)
        }
    }
}

extension View {
    func bulkJobPresentation() -> some View { modifier(BulkJobPresentation()) }
}

struct BulkJobSheet: View {
    let id: UUID
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let center = app.bulk!
        let record = center.active?.id == id ? center.active : center.presented
        NavigationStack {
            if let record {
                content(record, center: center)
                    .navigationTitle(record.action.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            if record.state == .running {
                                Button("Hide") { dismiss() }
                                    .accessibilityIdentifier("job.hide")
                            } else {
                                Button("Done") {
                                    center.acknowledge(record)
                                    dismiss()
                                }
                                .fontWeight(.semibold)
                                .accessibilityIdentifier("job.done")
                            }
                        }
                    }
            }
        }
        .interactiveDismissDisabled(false)
    }

    private func content(_ record: BulkJobRecord, center: BulkJobCenter) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    switch record.state {
                    case .running:
                        ProgressView(value: Double(record.completed), total: Double(max(record.bookIDs.count, 1))) {
                            Text("\(record.completed) of \(record.bookIDs.count) books")
                                .accessibilityIdentifier("job.progress")
                        }
                        if center.isPaused {
                            Label("Paused: the server can’t be reached. It continues when the server is back.",
                                  systemImage: "pause.circle")
                                .font(.footnote).foregroundStyle(.orange)
                                .accessibilityIdentifier("job.paused")
                        }
                        Text("You can close this; the change continues and reports when it ends.")
                            .font(.footnote).foregroundStyle(.secondary)
                    case .finished:
                        Label(record.refused.isEmpty && record.failed.isEmpty ? "Finished" : "Finished with problems",
                              systemImage: record.refused.isEmpty && record.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(record.refused.isEmpty && record.failed.isEmpty ? .green : .orange)
                            .font(.headline)
                    case .cancelled:
                        Label("Cancelled", systemImage: "stop.circle").font(.headline)
                    case .interrupted:
                        Label("Interrupted", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.headline)
                        Text("The app stopped while this was running. Below is what completed before it stopped.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(record.summary)
                        .font(.subheadline)
                        .accessibilityIdentifier("job.summary")
                    if let duration = record.duration, record.completed > 0, record.state != .running {
                        Text("\(record.completed) books in \(duration.formatted(.number.precision(.fractionLength(1)))) s")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                if record.state == .running {
                    Button("Stop After the Current Books", role: .destructive) { center.cancel() }
                        .accessibilityIdentifier("job.cancel")
                }
                if record.state != .running, !record.failed.isEmpty {
                    Button("Retry \(record.failed.count) Failed") { center.retryFailed(record) }
                        .disabled(center.isRunning)
                        .accessibilityIdentifier("job.retry")
                }
                if record.state == .cancelled || record.state == .interrupted, !record.notAttempted.isEmpty {
                    Button("Continue with \(record.notAttempted.count) Not Done") { center.resume(record) }
                        .disabled(center.isRunning)
                        .accessibilityIdentifier("job.resume")
                }
            }
            if !record.refused.isEmpty {
                Section {
                    ForEach(record.refused, id: \.0) { id, reason in
                        ProblemRow(title: record.titles[id] ?? "Book \(id)", message: reason)
                    }
                } header: {
                    Text("Not Changed, to Protect Data")
                } footer: {
                    Text("These would have damaged other data on the server, so nothing was sent for them.")
                }
            }
            if !record.failed.isEmpty {
                Section("Failed") {
                    ForEach(record.failed, id: \.0) { id, message in
                        ProblemRow(title: record.titles[id] ?? "Book \(id)", message: message)
                    }
                }
            }
            if record.state != .running, !record.succeeded.isEmpty {
                Section("Changed") {
                    ForEach(record.succeeded, id: \.self) { id in
                        Text(record.titles[id] ?? "Book \(id)")
                    }
                }
            }
        }
        .accessibilityIdentifier("job.list")
    }
}

private struct ProblemRow: View {
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(message).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("job.problem")
    }
}
