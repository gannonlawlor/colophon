import CWAClient
import LibraryStore
import LibrarySync
import SwiftUI

/// The metadata editor sheet, opened from a book's detail screen.
struct MetadataEditorView: View {
    @State var model: MetadataEditorViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDiscard = false
    @State private var fetchModel: MetadataSearchModel?

    var body: some View {
        NavigationStack {
            Group {
                switch model.loadState {
                case .loading:
                    ProgressView("Loading from the server…")
                        .accessibilityIdentifier("editor.loading")
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Can’t Edit", systemImage: "pencil.slash")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { Task { await model.load() } }
                    }
                    .accessibilityIdentifier("editor.loadFailed")
                case .loaded:
                    MetadataForm(model: model)
                }
            }
            .navigationTitle("Edit Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.hasChanges ? "Cancel" : "Close") {
                        if model.hasChanges { confirmsDiscard = true } else { dismiss() }
                    }
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("editor.cancel")
                }
                if model.fetch != nil, model.loadState == .loaded {
                    ToolbarItem(placement: .bottomBar) {
                        Button {
                            openFetch()
                        } label: {
                            Label("Fetch Metadata", systemImage: "sparkle.magnifyingglass")
                                .labelStyle(.titleAndIcon)
                        }
                        .disabled(model.isSaving)
                        .accessibilityIdentifier("editor.fetchMetadata")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isSaving {
                        ProgressView().accessibilityLabel("Saving")
                    } else {
                        Button("Save") {
                            Task {
                                if await model.save() { dismiss() }
                            }
                        }
                        .fontWeight(.semibold)
                        .disabled(!model.canSave)
                        .accessibilityIdentifier("editor.save")
                    }
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                    .accessibilityIdentifier("editor.discard")
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Changes that were not saved are lost.")
            }
        }
        .interactiveDismissDisabled(model.hasChanges || model.isSaving)
        .sheet(item: $fetchModel) { search in
            if let fetch = model.fetch {
                MetadataFetchView(model: search, context: .editor(onApply: { reviewed, save in
                    model.apply(reviewed)
                    if save {
                        Task {
                            if await model.save() { dismiss() }
                        }
                    }
                }), service: fetch.service, vocabulary: fetch.vocabulary, canEdit: fetch.canEdit)
            }
        }
        .task {
            if model.base == nil { await model.load() }
        }
    }

    private func openFetch() {
        guard let fetch = model.fetch else { return }
        fetchModel = MetadataSearchModel(subject: model.searchSubject, service: fetch.service, vocabulary: fetch.vocabulary,
                                         preferences: fetch.providers)
    }
}

extension MetadataSearchModel: Identifiable {
    nonisolated var id: Int { subject.bookID }
}

private struct MetadataForm: View {
    @Bindable var model: MetadataEditorViewModel
    @State private var scrollTarget = EditorScrollTarget()

    var body: some View {
        let errors = model.validationErrors
        ScrollViewReader { proxy in
            form(errors)
                .onAppear { scrollTarget.proxy = proxy }
                .environment(\.scrollEditorTo, EditorScroller(scrollTarget))
        }
    }

    private func form(_ errors: [EditableField: String]) -> some View {
        Form {
            if let summary = model.saveSummary {
                Section {
                    let ok = model.lastReport?.failedFields.isEmpty == true && model.lastReport?.failedColumns.isEmpty == true
                    Label(summary, systemImage: ok ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(ok ? Color.secondary : Color.orange)
                        .accessibilityIdentifier("editor.summary")
                }
            }
            if let provider = model.appliedProvider {
                Section {
                    Label("Filled in from \(provider). Review the fields, then Save.", systemImage: "sparkle.magnifyingglass")
                        .font(.footnote)
                        .accessibilityIdentifier("editor.appliedProvider")
                    if let cover = model.pendingCover {
                        HStack(spacing: 12) {
                            RemoteCoverThumbnail(url: cover.url, width: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("New cover").font(.subheadline.weight(.semibold))
                                Text("Uploaded after the fields save.").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove", role: .destructive) { model.discardPendingCover() }
                                .buttonStyle(.borderless)
                                .font(.footnote)
                                .accessibilityIdentifier("editor.discardCover")
                        }
                    }
                    switch model.coverState {
                    case .saving?: Label("Uploading cover…", systemImage: "arrow.up.circle").font(.footnote)
                    case .saved?: Label("Cover saved", systemImage: "checkmark.circle").foregroundStyle(.green).font(.footnote)
                    case .failed(let message)?: Label("Cover not saved: \(message)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.footnote)
                    default: EmptyView()
                    }
                }
            }
            if !model.unexpectedChanges.isEmpty {
                Section {
                    ForEach(model.unexpectedChanges, id: \.description) { change in
                        Text(change.description).font(.footnote)
                    }
                } header: {
                    Text("Also Changed on the Server")
                } footer: {
                    Text("These fields were not edited here but differ after saving. They show the server’s current values.")
                }
                .accessibilityIdentifier("editor.unexpected")
            }

            Section {
                TextField("Title", text: $model.draft.title, axis: .vertical)
                    .accessibilityIdentifier("editor.title")
            } header: {
                Text("Title")
            } footer: {
                FieldFooter(model: model, fields: [.title], error: errors[.title])
            }

            NameListSection(
                title: "Authors", addPrompt: "Add author", items: $model.draft.authors, values: model.vocabulary.authors,
                reorderable: true, identifier: "authors", onAdd: model.addAuthor,
                footer: FieldFooter(model: model, fields: [.authors], error: errors[.authors],
                                    note: model.draft.authors.count > 1 ? "The first author is the main author. Touch and hold an author to reorder." : nil)
            )

            Section {
                SingleNameField(prompt: "Series", text: Binding(
                    get: { model.draft.series ?? "" },
                    set: { model.draft.series = $0.isEmpty ? nil : $0 }
                ), values: model.vocabulary.series, identifier: "editor.series", onCommit: model.canonicaliseSeries)
                if model.draft.series != nil {
                    LabeledContent("Number") {
                        TextField("1", text: $model.seriesIndexText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("editor.seriesIndex")
                    }
                }
            } header: {
                Text("Series")
            } footer: {
                FieldFooter(model: model, fields: [.series, .seriesIndex], error: errors[.seriesIndex])
            }

            NameListSection(
                title: "Tags", addPrompt: "Add tag", items: $model.draft.tags, values: model.vocabulary.tags,
                reorderable: false, identifier: "tags", onAdd: model.addTag,
                footer: FieldFooter(model: model, fields: [.tags], error: errors[.tags])
            )

            Section {
                RatingEditor(rating: $model.draft.rating)
            } header: {
                Text("Rating")
            } footer: {
                FieldFooter(model: model, fields: [.rating], error: nil)
            }

            Section {
                SingleNameField(prompt: "Publisher", text: Binding(
                    get: { model.draft.publisher ?? "" },
                    set: { model.draft.publisher = $0.isEmpty ? nil : $0 }
                ), values: model.vocabulary.publishers, identifier: "editor.publisher", onCommit: model.canonicalisePublisher)
                PublicationDateRow(date: $model.draft.pubdate)
            } header: {
                Text("Publication")
            } footer: {
                FieldFooter(model: model, fields: [.publisher, .pubdate], error: nil)
            }

            LanguagesSection(model: model)
            IdentifiersSection(model: model, error: errors[.identifiers])
            DescriptionSection(model: model, error: errors[.comments])
            CustomColumnSections(model: model)
        }
        .disabled(model.isSaving)
        .accessibilityIdentifier("editor.form")
    }
}

@MainActor
final class EditorScrollTarget {
    var proxy: ScrollViewProxy?
}

/// Stable, `Equatable` handle for scrolling the metadata editor form to a field without
/// rewriting `EnvironmentValues` with a fresh closure on every keystroke.
struct EditorScroller: Equatable {
    private let target: EditorScrollTarget

    init(_ target: EditorScrollTarget) {
        self.target = target
    }

    @MainActor
    func callAsFunction(_ id: String) {
        let target = self.target
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            withAnimation { target.proxy?.scrollTo(id, anchor: .top) }
        }
    }

    static func == (lhs: EditorScroller, rhs: EditorScroller) -> Bool {
        lhs.target === rhs.target
    }
}

extension EnvironmentValues {
    /// Scrolls the editor form to a row id (keeps suggestions above the keyboard).
    @Entry var scrollEditorTo: EditorScroller?
}

// MARK: - Field status

/// Under a section: validation error, save progress or the server's message.
private struct FieldFooter: View {
    let model: MetadataEditorViewModel
    let fields: [EditableField]
    let error: String?
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            ForEach(fields, id: \.self) { field in
                switch model.state(of: field) {
                case .pending?, .saving?:
                    Label("Saving \(field.description.lowercased())…", systemImage: "arrow.up.circle")
                case .saved?:
                    Label("\(field.description) saved", systemImage: "checkmark.circle").foregroundStyle(.green)
                case .failed(let message)?:
                    Label("\(field.description) not saved: \(message)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("editor.fieldError")
                case nil:
                    EmptyView()
                }
            }
            if let note { Text(note) }
        }
        .font(.footnote)
    }
}

// MARK: - Names

/// An ordered list of names (authors, tags) with delete, optional reorder, and an entry field
/// with suggestions from the library.
struct NameListSection<Footer: View>: View {
    let title: String
    let addPrompt: String
    @Binding var items: [String]
    let values: [FacetValue]
    let reorderable: Bool
    let identifier: String
    let onAdd: (String) -> Void
    let footer: Footer
    @Environment(\.scrollEditorTo) private var scrollTo
    @State private var entry = ""
    @FocusState private var focused: Bool

    var body: some View {
        Section {
            ForEach(items, id: \.self) { item in
                let index = items.firstIndex(of: item) ?? 0
                VStack(alignment: .leading, spacing: 2) {
                    Text(item)
                    NearDuplicateNote(name: item, values: values, onReplace: { replacement in
                        if let index = items.firstIndex(of: item) { items[index] = replacement }
                    })
                }
                .accessibilityIdentifier("editor.\(identifier).item")
                .contextMenu {
                    if reorderable, index > 0 {
                        Button { move(item, to: 0) } label: { Label("Move to Top", systemImage: "arrow.up.to.line") }
                        Button { move(item, to: index - 1) } label: { Label("Move Up", systemImage: "arrow.up") }
                    }
                    if reorderable, index < items.count - 1 {
                        Button { move(item, to: index + 1) } label: { Label("Move Down", systemImage: "arrow.down") }
                    }
                    Button(role: .destructive) { items.removeAll { $0 == item } } label: { Label("Remove", systemImage: "minus.circle") }
                }
                .accessibilityActions {
                    if reorderable, index > 0 {
                        Button("Move Up") { move(item, to: index - 1) }
                    }
                    if reorderable, index < items.count - 1 {
                        Button("Move Down") { move(item, to: index + 1) }
                    }
                    Button("Remove") { items.removeAll { $0 == item } }
                }
            }
            .onDelete { items.remove(atOffsets: $0) }
            .onMove(perform: reorderable ? { items.move(fromOffsets: $0, toOffset: $1) } : nil)

            TextField(addPrompt, text: $entry)
                .focused($focused)
                .submitLabel(.done)
                .autocorrectionDisabled()
                .onSubmit { commit(entry) }
                .accessibilityIdentifier("editor.\(identifier).entry")
                // Lifts the field to the top so its suggestions below clear the keyboard.
                .id("entry.\(identifier)")
                .onChange(of: entry) { if !entry.isEmpty { scrollTo?("entry.\(identifier)") } }
            SuggestionRows(query: entry, values: values, excluding: items, identifier: "editor.\(identifier).suggestion") { name in
                commit(name)
            }
            if !entry.isEmpty {
                NearDuplicateNote(name: entry, values: values, onReplace: { commit($0) })
            }
        } header: {
            Text(title)
        } footer: {
            footer
        }
    }

    private func move(_ item: String, to target: Int) {
        guard let from = items.firstIndex(of: item) else { return }
        items.remove(at: from)
        items.insert(item, at: min(max(0, target), items.count))
    }

    private func commit(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onAdd(trimmed)
        entry = ""
        focused = true
    }
}

/// One name with suggestions (series, publisher).
struct SingleNameField: View {
    let prompt: String
    @Binding var text: String
    let values: [FacetValue]
    let identifier: String
    let onCommit: () -> Void
    @Environment(\.scrollEditorTo) private var scrollTo
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $text)
            .focused($focused)
            .autocorrectionDisabled()
            .onSubmit(onCommit)
            .onChange(of: focused) { _, isFocused in if !isFocused { onCommit() } }
            .onChange(of: text) { if focused { scrollTo?("entry.\(identifier)") } }
            .accessibilityIdentifier(identifier)
            .id("entry.\(identifier)")
        if focused, NameMatching.exactMatch(text, in: values)?.name != text {
            SuggestionRows(query: text, values: values, excluding: [], identifier: identifier + ".suggestion", showsCreate: false) { name in
                text = name
                focused = false
            }
        }
        if !text.isEmpty {
            NearDuplicateNote(name: text, values: values, onReplace: { text = $0 })
        }
    }
}

/// Suggestion rows under an entry field: prefix matches first, then contains, with counts, then
/// an explicit "Create new" row.
private struct SuggestionRows: View {
    let query: String
    let values: [FacetValue]
    let excluding: [String]
    let identifier: String
    var showsCreate = true
    let onPick: (String) -> Void

    var body: some View {
        let rows = NameMatching.suggestions(for: query, in: values, excluding: excluding, limit: 6)
            .filter { showsCreate || $0.kind != .create }
        ForEach(rows) { row in
            Button {
                onPick(row.name)
            } label: {
                switch row.kind {
                case .existing(let count):
                    HStack {
                        Label {
                            Text(row.name).foregroundStyle(Color.primary)
                        } icon: {
                            Image(systemName: "magnifyingglass").foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        Text(count.formatted()).foregroundStyle(Color.secondary).monospacedDigit()
                            .accessibilityLabel("\(count) \(count == 1 ? "book" : "books")")
                    }
                case .create:
                    Label("Create new “\(row.name)”", systemImage: "plus.circle")
                }
            }
            .accessibilityIdentifier(row.kind == .create ? identifier + ".create" : identifier)
            .deleteDisabled(true)
            .moveDisabled(true)
        }
    }
}

/// "Similar to existing …" with a button to use the existing spelling instead.
private struct NearDuplicateNote: View {
    let name: String
    let values: [FacetValue]
    let onReplace: (String) -> Void

    var body: some View {
        if let similar = NameMatching.nearDuplicates(of: name, in: values).first {
            HStack(alignment: .firstTextBaseline) {
                Label("Similar to “\(similar.name)” (\(similar.bookCount) \(similar.bookCount == 1 ? "book" : "books"))",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Spacer()
                Button("Use It") { onReplace(similar.name) }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
            }
            .accessibilityIdentifier("editor.nearDuplicate")
        }
    }
}

// MARK: - Rating, date, languages

/// Five stars; each tap adds half a star up to the tapped star, a second tap on a full star
/// makes it half; the stepper and Clear are the accessible way.
struct RatingEditor: View {
    @Binding var rating: Int?
    var identifier = "editor.rating"
    var label = "Rating"

    var body: some View {
        let value = rating ?? 0
        HStack(spacing: 6) {
            ForEach(1...5, id: \.self) { star in
                let full = value >= star * 2
                let half = value == star * 2 - 1
                Button {
                    if full { rating = star * 2 - 1 } else if half { rating = star * 2 } else { rating = star * 2 }
                } label: {
                    Image(systemName: full ? "star.fill" : half ? "star.leadinghalf.filled" : "star")
                        .font(.title3)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(.yellow)
                }
                .buttonStyle(.borderless)
                .accessibilityHidden(true)
            }
            Spacer()
            if value > 0 {
                Button("Clear") { rating = nil }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value == 0 ? "None" : "\((Double(value) / 2).formatted()) of 5 stars")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: rating = min(10, value + 1)
            case .decrement: rating = value - 1 > 0 ? value - 1 : nil
            @unknown default: break
            }
        }
        .accessibilityIdentifier(identifier)
        Stepper("\(value == 0 ? "No rating" : "\((Double(value) / 2).formatted()) stars")", value: Binding(
            get: { value },
            set: { rating = $0 == 0 ? nil : $0 }
        ), in: 0...10)
        .accessibilityIdentifier(identifier + "Stepper")
    }
}

/// The publication date: a date picker, or "None".
private struct PublicationDateRow: View {
    @Binding var date: PublicationDate?

    var body: some View {
        if let current = date {
            DatePicker("Published", selection: Binding(
                get: { current.date },
                set: { date = PublicationDate(date: $0) }
            ), displayedComponents: .date)
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0) ?? .gmt)
            .accessibilityIdentifier("editor.pubdate")
            Button("Clear Publication Date", role: .destructive) { date = nil }
                .accessibilityIdentifier("editor.clearPubdate")
        } else {
            Button("Add Publication Date") {
                let now = PublicationDate(date: Date())
                date = PublicationDate(year: now.year, month: 1, day: 1)
            }
            .accessibilityIdentifier("editor.addPubdate")
        }
    }
}

private struct LanguagesSection: View {
    @Bindable var model: MetadataEditorViewModel

    var body: some View {
        Section {
            ForEach(model.draft.languages, id: \.self) { language in
                Text(language)
            }
            .onDelete { model.draft.languages.remove(atOffsets: $0) }
            .onMove { model.draft.languages.move(fromOffsets: $0, toOffset: $1) }
            Menu {
                ForEach(model.vocabulary.languageChoices.filter { name in
                    !model.draft.languages.contains { $0.lowercased() == name.lowercased() }
                }, id: \.self) { name in
                    Button(name) { model.addLanguage(name) }
                }
            } label: {
                Label("Add Language", systemImage: "plus")
            }
            .accessibilityIdentifier("editor.addLanguage")
        } header: {
            Text("Languages")
        } footer: {
            FieldFooter(model: model, fields: [.languages], error: nil)
        }
    }
}

// MARK: - Identifiers

private struct IdentifiersSection: View {
    @Bindable var model: MetadataEditorViewModel
    let error: String?

    static let suggestedTypes = ["isbn", "asin", "goodreads", "google", "hardcover", "amazon", "openlibrary", "librarything", "url"]

    var body: some View {
        Section {
            ForEach($model.draft.identifiers.indices, id: \.self) { index in
                IdentifierRow(identifier: $model.draft.identifiers[index])
            }
            .onDelete { model.draft.identifiers.remove(atOffsets: $0) }
            Menu {
                let used = Set(model.draft.identifiers.map { $0.type.lowercased() })
                ForEach(Self.suggestedTypes.filter { !used.contains($0) }, id: \.self) { type in
                    Button(IdentifierLinks.displayName(type)) {
                        model.draft.identifiers.append(BookIdentifier(type: type, value: ""))
                    }
                }
                Button("Other…") { model.draft.identifiers.append(BookIdentifier(type: "", value: "")) }
            } label: {
                Label("Add Identifier", systemImage: "plus")
            }
            .accessibilityIdentifier("editor.addIdentifier")
        } header: {
            Text("Identifiers")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !model.identifiersKnown {
                    Text("The server did not provide identifiers.")
                }
                FieldFooter(model: model, fields: [.identifiers], error: error)
            }
        }
    }
}

private struct IdentifierRow: View {
    @Binding var identifier: BookIdentifier

    var body: some View {
        HStack {
            TextField("Type", text: Binding(
                get: { identifier.type },
                set: { identifier = BookIdentifier(type: $0, value: identifier.value) }
            ))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .frame(maxWidth: 110)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Identifier type")
            TextField("Value", text: $identifier.value)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("\(IdentifierLinks.displayName(identifier.type)) value")
                .accessibilityIdentifier("editor.identifierValue")
        }
    }
}

// MARK: - Description

private struct DescriptionSection: View {
    @Bindable var model: MetadataEditorViewModel
    let error: String?

    var body: some View {
        Section {
            TextEditor(text: $model.descriptionText)
                .frame(minHeight: 160)
                .font(model.descriptionMode == .html ? .system(.footnote, design: .monospaced) : .body)
                .autocorrectionDisabled(model.descriptionMode == .html)
                .textInputAutocapitalization(model.descriptionMode == .html ? .never : .sentences)
                .accessibilityLabel("Description")
                .accessibilityIdentifier("editor.description")
            if model.descriptionMode == .markup {
                Button("Edit as HTML") { model.editDescriptionAsHTML() }
                    .font(.footnote)
            }
        } header: {
            Text("Description")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                switch model.descriptionMode {
                case .markup:
                    Text("A blank line starts a paragraph. **bold**, *italic*, [link](https://…), ## heading, - list item, > quote.")
                case .html:
                    Text("This description uses formatting the simple editor can’t show, so it is edited as HTML. The server removes tags it does not allow.")
                }
                FieldFooter(model: model, fields: [.comments], error: error)
            }
        }
    }
}
