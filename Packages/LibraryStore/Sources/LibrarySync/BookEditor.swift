import CWAClient
import Foundation
import LibraryStore
import os

/// A field the metadata editor can change. Cases are in save order: single-field routes first
/// (title before authors, series before its index), then the full-form fields.
public enum EditableField: String, CaseIterable, Sendable, Hashable, Comparable, CustomStringConvertible {
    case title, authors, series, seriesIndex, tags, publisher, languages, rating, comments, pubdate, identifiers

    /// Saved through the full edit form (no single-field route exists).
    public var usesFullForm: Bool { self == .pubdate || self == .identifiers }

    public var description: String {
        switch self {
        case .title: "Title"
        case .authors: "Authors"
        case .series: "Series"
        case .seriesIndex: "Series number"
        case .tags: "Tags"
        case .publisher: "Publisher"
        case .languages: "Languages"
        case .rating: "Rating"
        case .comments: "Description"
        case .pubdate: "Publication date"
        case .identifiers: "Identifiers"
        }
    }

    public static func < (lhs: EditableField, rhs: EditableField) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// Whether the field has the same value in `a` and `b`, with the server's equivalences
    /// (tag and language order, description whitespace, identifier type case).
    public func isEqual(_ a: BookMetadata, _ b: BookMetadata) -> Bool {
        switch self {
        case .title: a.title == b.title
        case .authors: a.authors == b.authors
        case .series: (a.series ?? "") == (b.series ?? "")
        case .seriesIndex: a.series == nil || b.series == nil || abs((a.seriesIndex ?? 1) - (b.seriesIndex ?? 1)) < 0.000_1
        case .tags: a.tags.sorted() == b.tags.sorted()
        case .publisher: (a.publisher ?? "") == (b.publisher ?? "")
        case .languages: a.languages.map { $0.lowercased() }.sorted() == b.languages.map { $0.lowercased() }.sorted()
        case .rating: (a.rating ?? 0) == (b.rating ?? 0)
        case .comments: ServerValueRules.normalisedDescription(a.comments) == ServerValueRules.normalisedDescription(b.comments)
        case .pubdate: a.pubdate == b.pubdate
        case .identifiers: MetadataComparison.identifierMap(a.identifiers) == MetadataComparison.identifierMap(b.identifiers)
        }
    }

    /// The field's value as text, for messages.
    public func text(in metadata: BookMetadata) -> String {
        switch self {
        case .title: metadata.title
        case .authors: metadata.authors.joined(separator: " & ")
        case .series: metadata.series ?? ""
        case .seriesIndex: metadata.seriesIndex.map(SeriesIndexValue.text) ?? ""
        case .tags: metadata.tags.joined(separator: ", ")
        case .publisher: metadata.publisher ?? ""
        case .languages: metadata.languages.joined(separator: ", ")
        case .rating: RatingValue.stars(metadata.rating)
        case .comments: metadata.comments ?? ""
        case .pubdate: metadata.pubdate?.formValue ?? ""
        case .identifiers: metadata.identifiers.map { "\($0.type):\($0.value)" }.joined(separator: ", ")
        }
    }

    /// Copies this field's value from `source` into `target`.
    public func copy(from source: BookMetadata, into target: inout BookMetadata) {
        switch self {
        case .title: target.title = source.title
        case .authors: target.authors = source.authors
        case .series: target.series = source.series
        case .seriesIndex: target.seriesIndex = source.seriesIndex
        case .tags: target.tags = source.tags
        case .publisher: target.publisher = source.publisher
        case .languages: target.languages = source.languages
        case .rating: target.rating = source.rating
        case .comments: target.comments = source.comments
        case .pubdate: target.pubdate = source.pubdate
        case .identifiers: target.identifiers = source.identifiers
        }
    }

    /// The fields that differ between the editor's starting point and its current values, in
    /// save order. A new series always carries its index.
    public static func changes(from base: BookMetadata, to edited: BookMetadata) -> [EditableField] {
        var fields = allCases.filter { !$0.isEqual(base, edited) }
        if fields.contains(.series), edited.series != nil, !fields.contains(.seriesIndex) {
            fields.append(.seriesIndex)
        }
        if edited.series == nil { fields.removeAll { $0 == .seriesIndex } }
        return fields.sorted()
    }
}

/// A custom column as the editor treats it: its definition (from the edit form) and whether it
/// holds several values (inferred from the library, `CustomColumnRules.looksMultiple`).
public struct EditableColumn: Sendable, Hashable, Identifiable {
    public var definition: CustomColumnDefinition
    public var isMultiple: Bool

    public init(definition: CustomColumnDefinition, isMultiple: Bool = false) {
        self.definition = definition
        self.isMultiple = isMultiple
    }

    public var id: String { definition.key }
    public var key: String { definition.key }
    public var label: String { definition.label }
    public var kind: CustomColumnDefinition.Kind { definition.kind }

    /// The listing value in `metadata` ("" when unset).
    public func value(in metadata: BookMetadata) -> String {
        metadata.customColumns[key] ?? ""
    }

    public func isEqual(_ a: BookMetadata, _ b: BookMetadata) -> Bool {
        CustomColumnRules.isEqual(kind, multiple: isMultiple, value(in: a), value(in: b))
    }

    /// The value as text for messages.
    public func text(in metadata: BookMetadata) -> String {
        let value = value(in: metadata)
        switch kind {
        case .rating: return RatingValue.stars(Int(value)).isEmpty ? "" : "\(RatingValue.stars(Int(value))) stars"
        case .bool: return CustomColumnRules.boolValue(value).map { $0 ? "Yes" : "No" } ?? ""
        case .text where isMultiple: return CustomColumnRules.items(value).joined(separator: ", ")
        default: return value
        }
    }
}

/// Where a field's save stands.
public enum FieldSaveState: Sendable, Equatable {
    case pending
    case saving
    case saved
    /// Not saved; the message says why (the server's own message when it gave one).
    case failed(String)

    public var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// The outcome of a save.
public struct SaveReport: Sendable, Equatable {
    /// Every field that was to be saved, with its final state (`saved` or `failed`).
    public var fields: [EditableField: FieldSaveState] = [:]
    /// The same for custom columns, by key.
    public var columns: [String: FieldSaveState] = [:]
    /// Fields the save did not intend to change that differ afterwards (the server changed them,
    /// or someone else did meanwhile). Surfaced to the user; never silently accepted.
    public var unexpectedChanges: [MetadataDiscrepancy] = []
    /// The server's state after the save, when it could be read.
    public var final: BookSnapshot?

    public init(fields: [EditableField: FieldSaveState] = [:], columns: [String: FieldSaveState] = [:],
                unexpectedChanges: [MetadataDiscrepancy] = [], final: BookSnapshot? = nil) {
        self.fields = fields
        self.columns = columns
        self.unexpectedChanges = unexpectedChanges
        self.final = final
    }

    public var allSaved: Bool { fields.values.allSatisfy { $0 == .saved } && columns.values.allSatisfy { $0 == .saved } }
    public var failedFields: [EditableField] { fields.filter { $0.value.isFailure }.map(\.key).sorted() }
    public var failedColumns: [String] { columns.filter { $0.value.isFailure }.map(\.key).sorted() }
}

/// Names already in the library, for the rename checks (CWA matches names case-insensitively
/// with SQL `LIKE` and renames the match everywhere).
public struct KnownNames: Sendable, Equatable {
    public var authors: [String] = []
    public var tags: [String] = []
    public var series: [String] = []
    public var publishers: [String] = []

    public init(authors: [String] = [], tags: [String] = [], series: [String] = [], publishers: [String] = []) {
        self.authors = authors
        self.tags = tags
        self.series = series
        self.publishers = publishers
    }
}

/// Saves edits to the server safely and writes the verified result through to the store.
///
/// The pipeline (ARCHITECTURE "Save pipeline"):
/// 1. Read the book fresh. A field the server changed since the editor opened is not saved
///    (no overwriting someone else's change).
/// 2. Validate each field against what the server would do with it (comma tags, `&` in an
///    author, names that would rename other values, invalid series numbers, unsafe markup).
/// 3. Single-field routes, one per changed field, in `EditableField` order.
/// 4. Publication date and identifiers through the full form, planned by `FullFormProtector`
///    from a form fetched after step 3, followed by single-field repairs of anything the form
///    mangled.
/// 5. Read the book again and decide every field from what the server now holds, not from
///    the responses (CWA answers some successful writes with 500). Other differences are
///    reported as unexpected changes.
/// 6. Write the final state to the store.
///
/// Writes are never retried: a failed field stays dirty in the editor for the user to retry.
public struct BookEditor: Sendable {
    let remote: any EditingRemote
    let store: LibraryStore
    let logger = Logger(subsystem: "com.jackabee.colophon", category: "BookEditor")

    public init(remote: any EditingRemote, store: LibraryStore) {
        self.remote = remote
        self.store = store
    }

    // MARK: - Reading

    /// The server's current state of a book, with the edit form (identifiers). Also refreshes the store.
    public func load(bookID: Int, titleHints: [String]) async throws -> BookSnapshot {
        let snapshot = try await remote.snapshot(bookID: bookID, titleHints: titleHints, includeForm: true)
        writeThrough(snapshot)
        return snapshot
    }

    /// Names in the local index, for rename checks and autocomplete.
    public func knownNames() -> KnownNames {
        func names(_ kind: FacetKind) -> [String] { ((try? store.facetValues(kind)) ?? []).map(\.name) }
        return KnownNames(authors: names(.author), tags: names(.tag), series: names(.series), publishers: names(.publisher))
    }

    // MARK: - Saving metadata

    /// The custom columns of a loaded edit form, with what the library says about multiple values.
    public func editableColumns(_ form: BookEditForm?) -> [EditableColumn] {
        guard let form else { return [] }
        let multiple = Set(((try? store.customColumnDefinitions()) ?? []).filter(\.isMultiple).map(\.key))
        return form.customColumns.map { EditableColumn(definition: $0, isMultiple: multiple.contains($0.key)) }
    }

    /// Saves the fields and custom columns that differ between `base` (what the editor loaded)
    /// and `edited`. Custom columns go through the same steps as fields: conflict check,
    /// validation, their single-field route, and a verified re-read.
    /// - Parameters:
    ///   - columns: the book's custom columns (`editableColumns(_:)`); others are not saved.
    ///   - progress: called on every field state change (from any task).
    ///   - columnProgress: the same for custom columns, by key.
    public func save(bookID: Int, base: BookMetadata, edited: BookMetadata, columns: [EditableColumn] = [],
                     progress: @escaping @Sendable (EditableField, FieldSaveState) -> Void = { _, _ in },
                     columnProgress: @escaping @Sendable (String, FieldSaveState) -> Void = { _, _ in }) async -> SaveReport {
        let changes = EditableField.changes(from: base, to: edited)
        let columnChanges = columns.filter { !$0.isEqual(base, edited) }
        var report = SaveReport()
        guard !changes.isEmpty || !columnChanges.isEmpty else { return report }
        for field in changes { report.fields[field] = .pending; progress(field, .pending) }
        for column in columnChanges { report.columns[column.key] = .pending; columnProgress(column.key, .pending) }

        func fail(_ field: EditableField, _ message: String) {
            report.fields[field] = .failed(message)
            progress(field, .failed(message))
        }
        func fail(_ column: EditableColumn, _ message: String) {
            report.columns[column.key] = .failed(message)
            columnProgress(column.key, .failed(message))
        }

        let hints = [edited.title, base.title]
        let needsForm = changes.contains(where: \.usesFullForm)

        // 1. Fresh state and conflicts.
        let before: BookSnapshot
        do {
            before = try await remote.snapshot(bookID: bookID, titleHints: hints, includeForm: needsForm)
        } catch {
            for field in changes { fail(field, Self.message(for: error)) }
            for column in columnChanges { fail(column, Self.message(for: error)) }
            return report
        }
        let server = before.metadata
        var pending: [EditableField] = []
        for field in changes {
            if field == .seriesIndex, changes.contains(.series) {
                pending.append(field) // the index follows the series being changed
            } else if !field.isEqual(base, server) {
                let now = field.text(in: server)
                fail(field, "Changed on the server since you started editing (it is now “\(now.isEmpty ? "empty" : now)”). Reopen the editor to see the current value.")
            } else {
                pending.append(field)
            }
        }

        var pendingColumns: [EditableColumn] = []
        for column in columnChanges {
            if !column.isEqual(base, server) {
                let now = column.text(in: server)
                fail(column, "Changed on the server since you started editing (it is now “\(now.isEmpty ? "empty" : now)”). Reopen the editor to see the current value.")
            } else {
                pendingColumns.append(column)
            }
        }

        // 2. Validation.
        let known = knownNames()
        pending = pending.filter { field in
            if let problem = Self.validate(field, edited: edited, current: server, known: known) {
                fail(field, problem)
                return false
            }
            return true
        }
        if pending.contains(.languages), let problem = await Self.checkLanguages(edited.languages, remote: remote) {
            fail(.languages, problem)
            pending.removeAll { $0 == .languages }
        }
        pendingColumns = pendingColumns.filter { column in
            let existing = column.isMultiple
                ? ((try? store.customColumnValues(key: column.key, multiple: true)) ?? []).map(\.name) : []
            if let problem = CustomColumnRules.validate(column.kind, multiple: column.isMultiple, column.value(in: edited), existing: existing) {
                fail(column, problem)
                return false
            }
            return true
        }

        // A first description goes through the form: the single-field route answers 500 before
        // committing it (see `FullFormChange.comments`), and the next read may not show it.
        let firstDescription = ServerValueRules.normalisedDescription(server.comments).isEmpty
            && !ServerValueRules.normalisedDescription(edited.comments).isEmpty
        let goesThroughForm = { (field: EditableField) in field.usesFullForm || (field == .comments && firstDescription) }

        // 3. Single-field routes.
        var attempted: [EditableField] = []
        var notes: [EditableField: String] = [:]
        var stopped = false
        for field in pending where !goesThroughForm(field) {
            if stopped { fail(field, "Not saved: an earlier change failed. Try again."); continue }
            if field == .seriesIndex, report.fields[.series]?.isFailure == true {
                fail(field, "Not saved because the series was not saved.")
                continue
            }
            progress(field, .saving)
            attempted.append(field)
            do {
                let (route, value, recompute) = Self.route(for: field, in: edited)
                _ = try await remote.editField(route, bookID: bookID, value: value, recomputeSort: recompute)
            } catch let error as CWAError {
                notes[field] = Self.message(for: error)
                switch error {
                case .rejected:
                    fail(field, Self.message(for: error))
                    attempted.removeLast()
                case .forbidden, .unauthorized, .rateLimited:
                    fail(field, Self.message(for: error))
                    attempted.removeLast()
                    stopped = true
                case .network:
                    stopped = true // may or may not have arrived: decided by the re-read
                case .sessionRenewed:
                    stopped = true // refused by the sign-in check, not sent again: the re-read shows it
                default:
                    break // e.g. a 500 after saving: decided by the re-read
                }
            } catch {
                notes[field] = Self.message(for: error)
                stopped = true
            }
        }

        // 3b. Custom columns, one route each.
        var attemptedColumns: [EditableColumn] = []
        var columnNotes: [String: String] = [:]
        for column in pendingColumns {
            if stopped { fail(column, "Not saved: an earlier change failed. Try again."); continue }
            columnProgress(column.key, .saving)
            attemptedColumns.append(column)
            do {
                let value = CustomColumnRules.routeValue(column.kind, multiple: column.isMultiple, column.value(in: edited))
                _ = try await remote.editCustomColumn(key: column.key, bookID: bookID, value: value)
            } catch let error as CWAError {
                columnNotes[column.key] = Self.message(for: error)
                switch error {
                case .rejected:
                    fail(column, Self.message(for: error))
                    attemptedColumns.removeLast()
                case .forbidden, .unauthorized, .rateLimited:
                    fail(column, Self.message(for: error))
                    attemptedColumns.removeLast()
                    stopped = true
                case .network, .sessionRenewed:
                    stopped = true
                default:
                    break
                }
            } catch {
                columnNotes[column.key] = Self.message(for: error)
                stopped = true
            }
        }

        // 4. Full form.
        let formFields = pending.filter(goesThroughForm)
        if !formFields.isEmpty {
            if stopped {
                for field in formFields { fail(field, "Not saved: an earlier change failed. Try again.") }
            } else {
                for field in formFields { progress(field, .saving) }
                var change = FullFormChange()
                if formFields.contains(.pubdate) { change.pubdate = .some(edited.pubdate) }
                if formFields.contains(.identifiers) { change.identifiers = edited.identifiers }
                if formFields.contains(.comments) { change.comments = edited.comments }
                switch await postFullForm(bookID: bookID, hints: hints, change: change, known: known) {
                case .refused(let message):
                    for field in formFields { fail(field, message) }
                case .posted(let note, let discrepancies, _):
                    attempted += formFields
                    if let note { for field in formFields { notes[field] = note } }
                    report.unexpectedChanges += discrepancies
                }
            }
        }

        // 5. Verify against a fresh read.
        let after: BookSnapshot
        do {
            after = try await remote.snapshot(bookID: bookID, titleHints: hints, includeForm: needsForm)
        } catch {
            for field in attempted {
                fail(field, "Could not confirm the change (\(Self.message(for: error))). Check the book before trying again.")
            }
            for column in attemptedColumns {
                fail(column, "Could not confirm the change (\(Self.message(for: error))). Check the book before trying again.")
            }
            return report
        }
        report.final = after
        let observed = after.metadata
        for field in attempted {
            if field.isEqual(edited, observed) {
                report.fields[field] = .saved
                progress(field, .saved)
            } else {
                let has = field.text(in: observed)
                let reason = notes[field].map { "\($0). " } ?? ""
                fail(field, "\(reason)The server has “\(has.isEmpty ? "nothing" : has)” instead.")
            }
        }

        for column in attemptedColumns {
            if column.isEqual(edited, observed) {
                report.columns[column.key] = .saved
                columnProgress(column.key, .saved)
            } else {
                let has = column.text(in: observed)
                let reason = columnNotes[column.key].map { "\($0). " } ?? ""
                fail(column, "\(reason)The server has “\(has.isEmpty ? "nothing" : has)” instead.")
            }
        }

        var expected = server
        for field in attempted { field.copy(from: edited, into: &expected) }
        let attemptedSet = Set(attempted)
        let ignored: Set<MetadataComparison.Field> = Set(attempted.map(Self.comparisonField))
            .union(attemptedSet.contains(.title) ? [.titleSort] : [])
            .union(attemptedSet.contains(.authors) ? [.authorSort] : [])
            .union(attemptedSet.contains(.series) ? [.seriesIndex] : [])
            .union(changes.map(Self.comparisonField)) // conflicting or refused fields are reported per field
            .union(columnChanges.map { .customColumn($0.key) })
        let unexpected = MetadataComparison.differences(expected: expected, observed: observed, compareIdentifiers: needsForm)
            .filter { !ignored.contains($0.field) }
            .map(\.discrepancy)
        for discrepancy in unexpected where !report.unexpectedChanges.contains(discrepancy) {
            report.unexpectedChanges.append(discrepancy)
        }
        if !report.unexpectedChanges.isEmpty {
            logger.warning("Book \(bookID): unexpected changes after save: \(report.unexpectedChanges.map(\.description).joined(separator: "; "))")
        }

        // 6. Write-through.
        writeThrough(after)
        return report
    }

    enum PostOutcome {
        case refused(String)
        /// Posted. `note` carries the server's error flash, if any; discrepancies are what the
        /// form changed that could not be repaired; `before` is the state the form was planned from.
        case posted(note: String?, discrepancies: [MetadataDiscrepancy], before: BookSnapshot)
    }

    /// Plans, posts and repairs one full-form submission.
    private func postFullForm(bookID: Int, hints: [String], change: FullFormChange, known: KnownNames) async -> PostOutcome {
        let fresh: BookSnapshot
        do {
            fresh = try await remote.snapshot(bookID: bookID, titleHints: hints, includeForm: true)
        } catch {
            return .refused(Self.message(for: error))
        }
        guard let form = fresh.form else { return .refused("The server did not provide the edit form.") }
        guard fresh.details != nil else {
            return .refused("The server did not return this book's details, so its rating cannot be preserved. Try again later.")
        }
        let plan: FullFormPlan
        switch FullFormProtector.plan(form: form, current: fresh.metadata, change: change, knownAuthors: known.authors) {
        case .success(let value): plan = value
        case .failure(let refusal): return .refused(refusal.localizedDescription)
        }

        var note: String?
        do {
            let response = try await remote.submitEditForm(plan.submission)
            note = response.errors.first
        } catch let error as CWAError {
            switch error {
            case .rejected, .forbidden, .unauthorized, .rateLimited, .sessionRenewed:
                // `.sessionRenewed`: the form never reached the editor, so nothing to repair.
                return .refused(Self.message(for: error))
            default:
                note = Self.message(for: error) // decided by the re-read
            }
        } catch {
            note = Self.message(for: error)
        }

        // Repair what the form mangled, from a fresh read.
        guard let observed = try? await remote.snapshot(bookID: bookID, titleHints: hints, includeForm: true) else {
            return .posted(note: note, discrepancies: [], before: fresh)
        }
        var (repairs, unrepairable) = FullFormProtector.reconcile(expected: plan.expected, observed: observed.metadata)
        // A first description that did not arrive is reported by the caller, never "repaired"
        // through the single-field route (that route is why it went through the form).
        if change.comments != nil { repairs.removeAll { $0.target == .field(.comments) } }
        for repair in repairs {
            logger.notice("Book \(bookID): repairing \(String(describing: repair.target)) after the full form")
            switch repair.target {
            case .field(let field):
                _ = try? await remote.editField(field, bookID: bookID, value: repair.value, recomputeSort: repair.recomputeSort)
            case .customColumn(let key):
                _ = try? await remote.editCustomColumn(key: key, bookID: bookID, value: repair.value)
            }
        }
        // Verify the repairs: whatever still differs from the expectation is reported, not assumed fixed.
        var remaining = unrepairable
        if !repairs.isEmpty {
            if let repaired = try? await remote.snapshot(bookID: bookID, titleHints: hints, includeForm: true) {
                remaining = MetadataComparison.differences(expected: plan.expected, observed: repaired.metadata).map(\.discrepancy)
            } else {
                remaining += repairs.map {
                    MetadataDiscrepancy(field: String(describing: $0.target), expected: $0.value, observed: "not verified (the server did not answer)")
                }
            }
        }
        // The intended changes are judged by the caller; report only collateral damage.
        var intended: Set<String> = [MetadataComparison.Field.pubdate.description, MetadataComparison.Field.identifiers.description]
        if change.comments != nil { intended.insert(MetadataComparison.Field.comments.description) }
        return .posted(note: note, discrepancies: remaining.filter { !intended.contains($0.field) }, before: fresh)
    }

    // MARK: - Covers

    public enum CoverSource: Sendable, Equatable {
        case image(CoverImage)
        /// A public `http(s)` URL the server downloads (it refuses local addresses and redirects).
        case url(String)
    }

    public struct CoverReplacement: Sendable, Equatable {
        /// The modification time before the change (identifies cached covers to drop).
        public var previousLastModified: Date?
        public var lastModified: Date?
        /// Collateral changes the form made that could not be repaired.
        public var discrepancies: [MetadataDiscrepancy]
    }

    /// Replaces a book's cover through the full form, verifies the server took it (has a cover,
    /// new modification time), repairs collateral changes and writes the result through.
    public func replaceCover(bookID: Int, titleHints: [String], source: CoverSource) async throws -> CoverReplacement {
        let change: FullFormChange = switch source {
        case .image(let image): FullFormChange(coverImage: image)
        case .url(let url): FullFormChange(coverURL: url)
        }
        let previous = try? store.bookDetail(id: bookID)?.lastModified
        switch await postFullForm(bookID: bookID, hints: titleHints, change: change, known: knownNames()) {
        case .refused(let message):
            throw CWAError.rejected(message)
        case .posted(let note, let discrepancies, let before):
            let after = try await remote.snapshot(bookID: bookID, titleHints: titleHints, includeForm: true)
            writeThrough(after)
            let oldStamp = before.details?.lastModified
            let newStamp = after.details?.lastModified
            guard after.listing.hasCover, let newStamp, newStamp != oldStamp else {
                throw CWAError.rejected(note ?? "The server did not take the new cover.")
            }
            return CoverReplacement(previousLastModified: oldStamp ?? previous ?? nil, lastModified: newStamp, discrepancies: discrepancies)
        }
    }

    // MARK: - Write-through

    /// Stores a snapshot: listing row, details, identifiers (when the form was read).
    public func writeThrough(_ snapshot: BookSnapshot) {
        do {
            try store.upsertBooks([BookInput(snapshot.listing)])
            if let details = snapshot.details { try store.applyEnrichment([EnrichmentInput(details)]) }
            if let form = snapshot.form {
                try store.setIdentifiers(form.identifiers.map { (type: $0.type, value: $0.value) }, bookID: form.bookID)
                try store.replaceCustomColumnDefinitions(form.customColumns.map(CustomColumnSchema.init))
            }
        } catch {
            logger.error("Write-through failed for book \(snapshot.bookID): \(error)")
        }
    }

    // MARK: - Rules

    /// Why a field cannot be saved as edited, or `nil`.
    static func validate(_ field: EditableField, edited: BookMetadata, current: BookMetadata, known: KnownNames) -> String? {
        func renames(_ value: String, among names: [String], kind: String) -> String? {
            let victims = ServerValueRules.renameVictims(of: value, among: names)
            guard !victims.isEmpty else { return nil }
            let list = victims.map { "“\($0)”" }.joined(separator: ", ")
            return "The server would rename the existing \(kind) \(list) to “\(value)” on every book. Use the existing spelling instead."
        }
        switch field {
        case .title:
            if edited.title.trimmingCharacters(in: .whitespaces).isEmpty { return "A title is required." }
        case .authors:
            if edited.authors.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { return "At least one author is required." }
            if let bad = ServerValueRules.ampersandValues(edited.authors).first {
                return "“\(bad)” contains “&”, which the server treats as a separator between authors."
            }
            for author in edited.authors { if let problem = renames(author, among: known.authors, kind: "author") { return problem } }
        case .series:
            if let series = edited.series, let problem = renames(series, among: known.series, kind: "series") { return problem }
        case .seriesIndex:
            if let index = edited.seriesIndex, index < 0 || !index.isFinite { return "The series number must be zero or more." }
        case .tags:
            if let bad = ServerValueRules.commaValues(edited.tags).first {
                return "“\(bad)” contains a comma, which the server treats as a separator between tags."
            }
            for tag in edited.tags { if let problem = renames(tag, among: known.tags, kind: "tag") { return problem } }
        case .publisher:
            if let publisher = edited.publisher, let problem = renames(publisher, among: known.publishers, kind: "publisher") { return problem }
        case .languages:
            break // the server validates and answers with a message
        case .rating:
            if let rating = edited.rating, !(0...10).contains(rating) { return "The rating must be between 0 and 5 stars." }
        case .comments:
            let hazards = ServerValueRules.descriptionHazards(edited.comments)
            if !hazards.isEmpty { return "The server would change this description: \(hazards.joined(separator: "; "))." }
        case .pubdate:
            break
        case .identifiers:
            let types = edited.identifiers.map { $0.type.trimmingCharacters(in: .whitespaces).lowercased() }
            if types.contains(where: \.isEmpty) { return "Every identifier needs a type." }
            if Set(types).count != types.count { return "Each identifier type can be used once." }
            if edited.identifiers.contains(where: { $0.value.trimmingCharacters(in: .whitespaces).isEmpty }) { return "Every identifier needs a value." }
        }
        return nil
    }

    /// Why the server would not store `names` exactly, or `nil` when every name is one it knows.
    ///
    /// CWA matches language names against its table for the account's locale ("Englisch" for a
    /// German account) and does not refuse the rest: it commits the known names, drops the
    /// unknown ones and, with no known name at all, clears the book's languages. So every name is
    /// confirmed with the server's own list first and nothing is sent unless all of them are.
    static func checkLanguages(_ names: [String], remote: any EditingRemote) async -> String? {
        let cleaned = names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let bad = cleaned.first(where: { $0.contains(",") }) {
            return "“\(bad)” contains a comma, which the server treats as a separator between languages."
        }
        for name in cleaned {
            let matches: [String]
            do {
                matches = try await remote.languageNames(matching: name)
            } catch {
                return "Could not check the language “\(name)” with the server, so it was not saved. \(message(for: error))"
            }
            if matches.contains(where: { $0.lowercased() == name.lowercased() }) { continue }
            // "Spanisch" for "Spanisch; Kastilianisch": the server's name has more parts.
            let fuller = matches.filter { match in
                match.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } == name.lowercased()
            }
            if fuller.count == 1 {
                return "The server calls this language “\(fuller[0])”. Choose that name instead of “\(name)”."
            }
            return "The server does not know a language called “\(name)” in your account's interface language. Choose one of the suggested names."
        }
        return nil
    }

    /// The single-field route and value for a field.
    static func route(for field: EditableField, in metadata: BookMetadata) -> (BookField, String, Bool) {
        switch field {
        case .title: (.title, metadata.title, true)
        case .authors: (.authors, metadata.authors.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " & "), true)
        case .series: (.series, metadata.series ?? "", true)
        case .seriesIndex: (.seriesIndex, SeriesIndexValue.text(metadata.seriesIndex ?? 1), true)
        case .tags: (.tags, metadata.tags.joined(separator: ","), true)
        case .publisher: (.publishers, metadata.publisher ?? "", true)
        case .languages: (.languages, metadata.languages.joined(separator: ", "), true)
        case .rating: (.rating, RatingValue.stars(metadata.rating), true)
        case .comments: (.comments, metadata.comments ?? "", true)
        case .pubdate, .identifiers: preconditionFailure("\(field) has no single-field route")
        }
    }

    static func comparisonField(_ field: EditableField) -> MetadataComparison.Field {
        switch field {
        case .title: .title
        case .authors: .authors
        case .series: .series
        case .seriesIndex: .seriesIndex
        case .tags: .tags
        case .publisher: .publisher
        case .languages: .languages
        case .rating: .rating
        case .comments: .comments
        case .pubdate: .pubdate
        case .identifiers: .identifiers
        }
    }

    /// A user-facing message for a write error.
    public static func message(for error: any Error) -> String {
        if let error = error as? CWAError {
            switch error {
            case .forbidden: return "Your account is not allowed to make this change."
            case .rejected(let message): return message
            default: return error.localizedDescription
            }
        }
        if let refusal = error as? FullFormRefusal { return refusal.localizedDescription }
        return error.localizedDescription
    }
}
