import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Observation

/// The server side of the metadata editor. `live` uses the verified save pipeline.
struct MetadataEditorService: Sendable {
    var load: @Sendable (_ bookID: Int, _ titleHints: [String]) async throws -> BookSnapshot
    /// Saves fields and custom columns together (one pipeline run).
    var save: @Sendable (_ bookID: Int, _ base: BookMetadata, _ edited: BookMetadata, _ columns: [EditableColumn],
                         _ progress: @escaping @Sendable (EditableField, FieldSaveState) -> Void,
                         _ columnProgress: @escaping @Sendable (String, FieldSaveState) -> Void) async -> SaveReport
    /// Replaces the cover from a provider's URL (after "Fetch Metadata" chose one).
    var replaceCover: @Sendable (_ bookID: Int, _ titleHints: [String], _ url: String) async throws -> Void = { _, _, _ in
        throw CWAError.rejected("Covers cannot be replaced here.")
    }

    /// The custom columns of a loaded book (definitions from its edit form).
    var columns: @Sendable (_ snapshot: BookSnapshot) -> [EditableColumn] = { snapshot in
        snapshot.form?.customColumns.map { EditableColumn(definition: $0) } ?? []
    }

    static func live(editor: BookEditor) -> MetadataEditorService {
        MetadataEditorService(
            load: { bookID, hints in try await editor.load(bookID: bookID, titleHints: hints) },
            save: { bookID, base, edited, columns, progress, columnProgress in
                await editor.save(bookID: bookID, base: base, edited: edited, columns: columns,
                                  progress: progress, columnProgress: columnProgress)
            },
            replaceCover: { bookID, hints, url in _ = try await editor.replaceCover(bookID: bookID, titleHints: hints, source: .url(url)) },
            columns: { snapshot in editor.editableColumns(snapshot.form) }
        )
    }
}

/// Values in the library offered while editing (from the local index, with book counts).
struct EditorVocabulary: Sendable {
    var authors: [FacetValue] = []
    var tags: [FacetValue] = []
    var series: [FacetValue] = []
    var publishers: [FacetValue] = []
    var languages: [FacetValue] = []
    /// The account's locale from the last full sync: the language of the server's language names.
    var accountLocale: String?

    static func load(from store: LibraryStore) -> EditorVocabulary {
        func values(_ kind: FacetKind) -> [FacetValue] { (try? store.facetValues(kind)) ?? [] }
        return EditorVocabulary(authors: values(.author), tags: values(.tag), series: values(.series),
                                publishers: values(.publisher), languages: values(.language),
                                accountLocale: try? store.syncValue(SyncStateKey.accountLocale))
    }

    /// Language names the server accepts (display names in the account's interface language),
    /// those in the library first. The common ones are suggestions in the account's locale; the
    /// save pipeline confirms every name with the server before writing it.
    var languageChoices: [String] {
        LanguageNames.choices(known: languages.map { (name: $0.name, count: $0.bookCount) }, locale: accountLocale)
    }
}

/// The metadata editor: loads the book fresh from the server, tracks a draft against what was
/// loaded, and saves only the changed fields through the pipeline, showing progress per field.
/// Fields that fail keep their edited value (still dirty) with the server's message; fields that
/// saved take the server's value.
@MainActor
@Observable
final class MetadataEditorViewModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    enum DescriptionMode: Equatable {
        /// Lightweight markup (`DescriptionMarkup`).
        case markup
        /// HTML source, for descriptions the markup cannot represent exactly.
        case html
    }

    let bookID: Int
    let titleHint: String
    private(set) var loadState: LoadState = .loading
    /// The server's values the draft is compared against.
    private(set) var base: BookMetadata?
    var draft = BookMetadata(title: "", titleSort: "", authors: [], authorSort: "")
    /// The description as edited (markup or HTML source, see `descriptionMode`).
    var descriptionText = ""
    private(set) var descriptionMode: DescriptionMode = .markup
    /// The series number as typed.
    var seriesIndexText = ""
    private(set) var identifiersKnown = false
    private(set) var fieldStates: [EditableField: FieldSaveState] = [:]
    /// The book's custom columns (empty when the server has none: the section is hidden).
    private(set) var columns: [EditableColumn] = []
    private(set) var columnStates: [String: FieldSaveState] = [:]
    private(set) var isSaving = false
    private(set) var unexpectedChanges: [MetadataDiscrepancy] = []
    /// The last save's outcome, for the summary line.
    private(set) var lastReport: SaveReport?
    let vocabulary: EditorVocabulary
    /// A cover chosen in "Fetch Metadata", uploaded after the fields save.
    private(set) var pendingCover: PendingCover?
    /// The pending cover's save progress.
    private(set) var coverState: FieldSaveState?
    /// Which provider the last applied proposal came from (shown at the top of the form).
    private(set) var appliedProvider: String?

    /// Provider search for "Fetch Metadata" (`nil` hides it).
    var fetch: MetadataFetchSetup?
    /// Choices from "Apply and Review" on book detail, applied once the book has loaded.
    var reviewOnLoad: ReviewedProposal?

    struct PendingCover: Equatable {
        var url: String
        var providerName: String
    }

    private let service: MetadataEditorService

    init(bookID: Int, titleHint: String, service: MetadataEditorService, vocabulary: EditorVocabulary) {
        self.bookID = bookID
        self.titleHint = titleHint
        self.service = service
        self.vocabulary = vocabulary
    }

    // MARK: - Loading

    func load() async {
        loadState = .loading
        do {
            let snapshot = try await service.load(bookID, [titleHint])
            columns = service.columns(snapshot)
            adopt(snapshot.metadata, keeping: [])
            identifiersKnown = snapshot.identifiersKnown
            loadState = .loaded
            if let reviewed = reviewOnLoad {
                reviewOnLoad = nil
                apply(reviewed)
            }
        } catch is CancellationError {
        } catch {
            loadState = .failed(Self.loadMessage(for: error))
        }
    }

    static func loadMessage(for error: any Error) -> String {
        if case CWAError.forbidden = error {
            return "Your account is not allowed to edit books on this server."
        }
        return "The book could not be loaded from the server. \(AppModel.message(for: error))"
    }

    /// Starts from `metadata`, keeping the draft's values for `kept` fields and columns.
    private func adopt(_ metadata: BookMetadata, keeping kept: [EditableField], keepingColumns keptColumns: [String] = []) {
        let edited = effectiveDraft
        base = metadata
        var next = metadata
        for field in kept { field.copy(from: edited, into: &next) }
        for key in keptColumns { next.customColumns[key] = edited.customColumns[key] }
        draft = next
        if !kept.contains(.seriesIndex) {
            seriesIndexText = metadata.series == nil ? "1" : SeriesIndexValue.text(metadata.seriesIndex ?? 1)
        }
        if !kept.contains(.comments) {
            if let markup = DescriptionMarkup.markup(fromHTML: metadata.comments) {
                descriptionMode = .markup
                descriptionText = markup
            } else {
                descriptionMode = .html
                descriptionText = metadata.comments ?? ""
            }
        }
    }

    // MARK: - Draft

    /// The draft with the description and series number converted for saving.
    var effectiveDraft: BookMetadata {
        var value = draft
        switch descriptionMode {
        case .markup: value.comments = DescriptionMarkup.html(fromMarkup: descriptionText)
        case .html:
            let trimmed = descriptionText.trimmingCharacters(in: .whitespacesAndNewlines)
            value.comments = trimmed.isEmpty ? nil : descriptionText
        }
        value.title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
        value.authors = value.authors.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        value.series = value.series.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
        value.publisher = value.publisher.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
        value.seriesIndex = value.series == nil ? base?.seriesIndex : (parsedSeriesIndex ?? base?.seriesIndex)
        value.identifiers = value.identifiers.map { BookIdentifier(type: $0.type.trimmingCharacters(in: .whitespaces), value: $0.value.trimmingCharacters(in: .whitespaces)) }
        return value
    }

    /// Changed fields in save order.
    var changes: [EditableField] {
        guard let base else { return [] }
        return EditableField.changes(from: base, to: effectiveDraft)
    }

    /// Custom columns whose value differs from what was loaded.
    var columnChanges: [EditableColumn] {
        guard let base else { return [] }
        let value = effectiveDraft
        return columns.filter { !$0.isEqual(base, value) }
    }

    var hasChanges: Bool { !changes.isEmpty || !columnChanges.isEmpty || pendingCover != nil }

    /// A custom column's value in the draft ("" when unset).
    func columnValue(_ column: EditableColumn) -> String {
        draft.customColumns[column.key] ?? ""
    }

    func setColumnValue(_ value: String, for column: EditableColumn) {
        draft.customColumns[column.key] = value.isEmpty ? nil : value
    }

    /// Values of a column elsewhere in the library (suggestions), filled by the view.
    var columnSuggestions: [String: [FacetValue]] = [:]

    /// Problems that block saving, by column key (only changed columns are checked).
    var columnErrors: [String: String] {
        var errors: [String: String] = [:]
        for column in columnChanges {
            let existing = (columnSuggestions[column.key] ?? []).map(\.name)
            if let problem = CustomColumnRules.validate(column.kind, multiple: column.isMultiple, columnValue(column),
                                                         existing: column.isMultiple ? existing : []) {
                errors[column.key] = problem
            }
        }
        return errors
    }

    func state(of column: EditableColumn) -> FieldSaveState? { columnStates[column.key] }

    var parsedSeriesIndex: Double? {
        let text = seriesIndexText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(text), value >= 0, value.isFinite else { return nil }
        return (value * 100).rounded() / 100
    }

    /// Problems that block saving, by field.
    var validationErrors: [EditableField: String] {
        var errors: [EditableField: String] = [:]
        let value = effectiveDraft
        if value.title.isEmpty { errors[.title] = "A title is required." }
        if value.authors.isEmpty { errors[.authors] = "At least one author is required." }
        if let bad = value.authors.first(where: { $0.contains("&") }) { errors[.authors] = "“\(bad)” contains “&”, which separates authors." }
        if let bad = value.tags.first(where: { $0.contains(",") }) { errors[.tags] = "“\(bad)” contains a comma, which separates tags." }
        if value.series != nil, parsedSeriesIndex == nil { errors[.seriesIndex] = "Enter a number such as 2 or 2.5." }
        let types = value.identifiers.map { $0.type.lowercased() }
        if types.contains(where: \.isEmpty) || value.identifiers.contains(where: { $0.value.isEmpty }) {
            errors[.identifiers] = "Every identifier needs a type and a value."
        } else if Set(types).count != types.count {
            errors[.identifiers] = "Each identifier type can be used once."
        }
        if descriptionMode == .html {
            let hazards = ServerValueRules.descriptionHazards(value.comments)
            if !hazards.isEmpty, changes.contains(.comments) {
                errors[.comments] = "The server would change this: \(hazards.joined(separator: "; "))."
            }
        }
        return errors
    }

    var canSave: Bool {
        loadState == .loaded && hasChanges && !isSaving && (changes.isEmpty || validationErrors.isEmpty) && columnErrors.isEmpty
    }

    // MARK: - Fetched metadata

    /// Puts the fields chosen in "Fetch Metadata" into the draft (tags and identifiers merge item
    /// by item into what is being edited). Nothing is saved until Save.
    func apply(_ reviewed: ReviewedProposal) {
        guard loadState == .loaded else { return }
        let fields = reviewed.comparison.selectedFields
        let before = effectiveDraft
        var next = reviewed.comparison.apply(to: before)
        // Fields the editor keeps as text are converted back.
        if fields.contains(.series) {
            seriesIndexText = SeriesIndexValue.text(next.seriesIndex ?? 1)
        } else {
            next.seriesIndex = draft.seriesIndex
        }
        if fields.contains(.description) {
            if let markup = DescriptionMarkup.markup(fromHTML: next.comments) {
                descriptionMode = .markup
                descriptionText = markup
            } else {
                descriptionMode = .html
                descriptionText = next.comments ?? ""
            }
        }
        next.comments = draft.comments
        draft = next
        if let url = reviewed.coverURL {
            pendingCover = PendingCover(url: url, providerName: reviewed.providerName)
            coverState = nil
        }
        appliedProvider = reviewed.providerName
    }

    /// The book as being edited, for a provider search.
    var searchSubject: MetadataSearchSubject {
        let value = effectiveDraft
        let isbn = value.identifiers.first { $0.type.lowercased() == "isbn" }?.value
        return MetadataSearchSubject(bookID: bookID, title: value.title.isEmpty ? titleHint : value.title,
                                     authors: value.authors, isbn: isbn)
    }

    func discardPendingCover() {
        pendingCover = nil
        coverState = nil
    }

    // MARK: - Token editing

    func addAuthor(_ name: String) {
        let canonical = NameMatching.canonical(name, in: vocabulary.authors)
        guard !canonical.isEmpty, !draft.authors.contains(where: { $0.lowercased() == canonical.lowercased() }) else { return }
        draft.authors.append(canonical)
    }

    func addTag(_ name: String) {
        let canonical = NameMatching.canonical(name, in: vocabulary.tags)
        guard !canonical.isEmpty, !draft.tags.contains(where: { $0.lowercased() == canonical.lowercased() }) else { return }
        draft.tags.append(canonical)
    }

    func addLanguage(_ name: String) {
        guard !draft.languages.contains(where: { $0.lowercased() == name.lowercased() }) else { return }
        draft.languages.append(name)
    }

    /// Settles a typed series or publisher on the existing spelling when it differs only in case.
    func canonicaliseSeries() {
        if let series = draft.series { draft.series = NameMatching.canonical(series, in: vocabulary.series) }
    }

    func canonicalisePublisher() {
        if let publisher = draft.publisher { draft.publisher = NameMatching.canonical(publisher, in: vocabulary.publishers) }
    }

    /// Switches the description to HTML source (always possible, never lossy).
    func editDescriptionAsHTML() {
        guard descriptionMode == .markup else { return }
        descriptionText = effectiveDraft.comments ?? ""
        descriptionMode = .html
    }

    // MARK: - Saving

    /// Saves the changed fields. Returns `true` when everything saved and nothing unexpected
    /// happened (the editor can close).
    @discardableResult
    func save() async -> Bool {
        guard canSave, let base else { return false }
        isSaving = true
        unexpectedChanges = []
        let edited = effectiveDraft
        var succeeded = true
        let changedColumns = columnChanges
        if !changes.isEmpty || !changedColumns.isEmpty {
            fieldStates = Dictionary(uniqueKeysWithValues: changes.map { ($0, FieldSaveState.pending) })
            columnStates = Dictionary(uniqueKeysWithValues: changedColumns.map { ($0.key, FieldSaveState.pending) })
            let report = await service.save(bookID, base, edited, columns, { [weak self] field, state in
                Task { @MainActor in
                    guard let self, self.isSaving else { return }
                    self.fieldStates[field] = state
                }
            }, { [weak self] key, state in
                Task { @MainActor in
                    guard let self, self.isSaving else { return }
                    self.columnStates[key] = state
                }
            })
            fieldStates = report.fields
            columnStates = report.columns
            unexpectedChanges = report.unexpectedChanges
            lastReport = report
            if let final = report.final {
                adopt(final.metadata, keeping: report.failedFields, keepingColumns: report.failedColumns)
                identifiersKnown = identifiersKnown || final.identifiersKnown
            }
            succeeded = report.allSaved && report.unexpectedChanges.isEmpty
        }
        if let cover = pendingCover {
            coverState = .saving
            do {
                try await service.replaceCover(bookID, [edited.title, titleHint], cover.url)
                coverState = .saved
                pendingCover = nil
            } catch {
                coverState = .failed(BookEditor.message(for: error))
                succeeded = false
            }
        }
        isSaving = false
        return succeeded
    }

    func state(of field: EditableField) -> FieldSaveState? { fieldStates[field] }

    /// One line summarising the last save.
    var saveSummary: String? {
        guard !isSaving else { return nil }
        if case .failed(let message) = coverState {
            return "Cover not saved: \(message)"
        }
        guard let report = lastReport else { return coverState == .saved ? "Cover saved." : nil }
        let labels = Dictionary(columns.map { ($0.key, $0.label) }, uniquingKeysWith: { first, _ in first })
        let failed = report.failedFields.map(\.description) + report.failedColumns.map { labels[$0] ?? $0 }
        if failed.isEmpty { return report.unexpectedChanges.isEmpty ? "Saved." : "Saved, but the server also changed other fields (see below)." }
        let saved = report.fields.filter { $0.value == .saved }.count + report.columns.filter { $0.value == .saved }.count
        let total = report.fields.count + report.columns.count
        let names = failed.joined(separator: ", ")
        return saved > 0 ? "Saved \(saved) of \(total) changes. Not saved: \(names)." : "Not saved: \(names)."
    }
}

/// What "Fetch Metadata" needs: the provider service, the library's names and the edit right.
struct MetadataFetchSetup {
    var service: MetadataFetchService
    var vocabulary: LibraryVocabulary
    var canEdit: Bool
    /// The provider choice (order, skipped), shared by every book.
    var providers: MetadataProviderPreferences?
}
