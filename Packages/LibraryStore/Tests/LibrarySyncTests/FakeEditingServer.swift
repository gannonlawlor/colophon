import CWAClient
import Foundation
@testable import LibrarySync

/// An in-memory CWA for the editing pipeline, with the quirks the pipeline must survive
/// (API_NOTES §5): tags split on commas everywhere, the full form recomputes the author sort,
/// truncates half stars when the rating field shows the template's value, and adding a first
/// description through the single-field route answers 500 without committing: the edit form
/// shows the text, the listing does not, and it is stored only when a later write commits it.
///
/// Each CWA 4.0.8 bug has a switch in `quirks`, so the pipeline is tested both against 4.0.8 and
/// against a later server that fixed it (`Quirks.fixed`).
final class FakeEditingServer: EditingRemote, @unchecked Sendable {
    /// The CWA 4.0.8 bugs the editing pipeline works around (API_NOTES §5, STATUS "Known issues").
    struct Quirks: Sendable {
        /// `/ajax/editbooks/is_archived` toggles on anything but "True"; `read_status` "False" on a
        /// book that was never read marks it read.
        var stateValueRoutesToggle = true
        /// `/ajax/editbooks/comments` for a book with no description answers 500 and leaves the
        /// text uncommitted.
        var firstDescriptionUncommitted = true
        /// The full form splits tags that contain a comma.
        var formSplitsCommaTags = true
        /// The full form recomputes the author sort.
        var formRecomputesAuthorSort = true
        /// The edit form shows the rating truncated to whole stars (the web UI then saves that).
        var formTruncatesHalfStars = true

        static let cwa408 = Quirks()
        static let fixed = Quirks(stateValueRoutesToggle: false, firstDescriptionUncommitted: false, formSplitsCommaTags: false,
                                  formRecomputesAuthorSort: false, formTruncatesHalfStars: false)
    }

    struct Book {
        var id: Int
        var uuid: String
        var title: String
        var titleSort: String
        var authors: [String]
        var authorSort: String
        var series: String?
        var seriesIndex: Double = 1
        var tags: [String]
        var publisher: String?
        var languages: [String] = ["English"]
        var comments: String?
        var rating: Int?
        var pubdate: PublicationDate?
        var identifiers: [BookIdentifier] = []
        var hasCover = true
        var isRead = false
        /// The account has a read record for the book (created by the first read change).
        var hasReadRecord = false
        var isArchived = false
        var lastModified = Date(timeIntervalSince1970: 1_800_000_000)
        /// Custom column values as the listing serialises them, by key.
        var columns: [String: String] = [:]
    }

    /// The library's custom columns (shown on every book's edit form) and which text columns
    /// take several values (the server knows; the form does not say).
    var columnDefinitions: [CustomColumnDefinition] = []
    var multipleColumns: Set<String> = []

    private let lock = NSLock()
    private var _books: [Int: Book] = [:]
    private var _shelves: [(shelf: RemoteShelf, books: [Int])] = []
    private var _writes: [String] = []
    private var _reads = 0
    private var _languageQueries: [String] = []
    /// An error answered after the write was committed (CWA's partial language write).
    private var _afterCommit: CWAError?
    /// First descriptions the single-field route left uncommitted, by book.
    private var _uncommittedComments: [Int: String] = [:]

    /// Errors to throw from a write route (`title`, `tags`, `form`, `toggleRead`, `shelfAdd`, …), once.
    var failures: [String: CWAError] = [:]
    /// Routes that save and then answer with an error (once).
    var saveThenFail: [String: CWAError] = [:]
    /// Runs after every write (to simulate concurrent changes or server side effects).
    var afterWrite: (@Sendable (String, inout Book) -> Void)?
    var knownLanguages = ["English", "French", "German"]
    /// Which 4.0.8 bugs this server has.
    var quirks = Quirks.cwa408
    /// `/ajax/toggleread` and `/ajax/togglearchived` exist (404 otherwise).
    var hasToggleRoutes = true
    /// What the client believes about the server (normally from the capability probe).
    var capabilities = ServerCapabilities.unknown
    /// Fields the edit form leaves out (a server whose form changed).
    var formOmits: Set<String> = []

    init(books: [Book], shelves: [(RemoteShelf, [Int])] = []) {
        for book in books { _books[book.id] = book }
        _shelves = shelves.map { (shelf: $0.0, books: $0.1) }
    }

    var writes: [String] { lock.withLock { _writes } }
    var reads: Int { lock.withLock { _reads } }
    func book(_ id: Int) -> Book { lock.withLock { _books[id]! } }
    var uncommittedComments: [Int: String] { lock.withLock { _uncommittedComments } }
    func update(_ id: Int, _ change: (inout Book) -> Void) { lock.withLock { change(&_books[id]!) } }
    var shelves: [(shelf: RemoteShelf, books: [Int])] { lock.withLock { _shelves } }

    // MARK: - Builders

    static func gatsby() -> Book {
        Book(id: 25, uuid: "uuid-25", title: "The Great Gatsby", titleSort: "Great Gatsby, The", authors: ["F. Scott Fitzgerald"],
             authorSort: "Fitzgerald, F. Scott", tags: ["American Literature", "Classics", "Jazz Age"], publisher: "Scribner",
             comments: "<p>Long Island, 1922.</p>", rating: 7, pubdate: PublicationDate(year: 1925, month: 4, day: 10),
             identifiers: [BookIdentifier(type: "isbn", value: "9780743273565")])
    }

    static func hound() -> Book {
        Book(id: 10, uuid: "uuid-10", title: "The Hound of the Baskervilles", titleSort: "Hound of the Baskervilles, The",
             authors: ["Arthur Conan Doyle"], authorSort: "Doyle, Arthur Conan", series: "Sherlock Holmes", seriesIndex: 5,
             tags: ["Classics", "Holmes, Sherlock", "Mystery"], publisher: "George Newnes", comments: nil, rating: 8,
             pubdate: PublicationDate(year: 1902, month: 4, day: 1))
    }

    // MARK: - Reads

    /// Authors as `/ajax/listbooks` sends them: Calibre's stored form (a comma inside a name is
    /// `|`), joined with `" & "`, then parsed by the real client code.
    func listedAuthors(_ book: Book) -> [String] {
        ListSplitting.splitAuthors(book.authors.map { $0.replacingOccurrences(of: ",", with: "|") }.joined(separator: " & "))
    }

    func listing(_ book: Book) -> RemoteBook {
        RemoteBook(id: book.id, uuid: book.uuid, title: book.title, titleSort: book.titleSort, authors: listedAuthors(book),
                   authorSort: book.authorSort, series: book.series, seriesIndex: book.series == nil ? nil : book.seriesIndex,
                   tags: book.tags.flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } },
                   publishers: book.publisher.map { [$0] } ?? [], languages: book.languages, comments: book.comments,
                   hasCover: book.hasCover, isbn: nil, dateAdded: Date(timeIntervalSince1970: 1_790_000_000), path: "",
                   isArchived: book.isArchived, isRead: book.isRead, fileCount: 1,
                   customColumns: columnDefinitions.compactMap { definition in
                       book.columns[definition.key].map { CustomColumnValue(key: definition.key, label: definition.label, value: $0) }
                   })
    }

    /// What the edit form shows for a column (stars for ratings, `a, b` for multiple values).
    func formValue(_ definition: CustomColumnDefinition, _ value: String) -> String {
        switch definition.kind {
        case .rating: RatingValue.stars(Int(value))
        case .text where multipleColumns.contains(definition.key): value.split(separator: ",").joined(separator: ", ")
        default: value
        }
    }

    /// `edit_cc_data` (API_NOTES §4.6): the route and the full form store custom columns alike.
    func applyColumn(_ key: String, sent: String, to book: inout Book) {
        guard let definition = columnDefinitions.first(where: { $0.key == key }) else { return } // success, nothing saved
        let value = sent.trimmingCharacters(in: .whitespaces)
        if value.isEmpty || value == "None" { book.columns[key] = nil; return }
        switch definition.kind {
        case .bool: book.columns[key] = value == "True" ? "True" : "False"
        case .rating: book.columns[key] = String(Int((Double(value) ?? 0) * 2))
        case .date: book.columns[key] = PublicationDate(formValue: value)?.formValue ?? "0101-01-01"
        case .text where multipleColumns.contains(key):
            let items = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            book.columns[key] = items.isEmpty ? nil : items.joined(separator: ",")
        default: book.columns[key] = value // no validation at all, like the server
        }
    }

    func form(_ book: Book) -> BookEditForm {
        var fields = [
            FormField("csrf_token", "token"),
            FormField("title", book.title),
            FormField("authors", book.authors.joined(separator: " & ")),
            FormField("tags", book.tags.joined(separator: ", ")),
            FormField("series", book.series ?? ""),
            FormField("series_index", SeriesIndexValue.text(book.seriesIndex)),
            FormField("rating", book.rating.map { quirks.formTruncatesHalfStars ? String($0 / 2) : RatingValue.stars($0) } ?? ""),
            FormField("cover_url", ""),
            FormField("pubdate", book.pubdate?.formValue ?? ""),
            FormField("publisher", book.publisher ?? ""),
            FormField("languages", book.languages.joined(separator: ", ")),
            FormField("comments", book.comments ?? _uncommittedComments[book.id] ?? ""),
        ]
        for (index, identifier) in book.identifiers.enumerated() {
            fields.append(FormField("identifier-type-\(index)", identifier.type))
            fields.append(FormField("identifier-val-\(index)", identifier.value))
        }
        for definition in columnDefinitions {
            fields.append(FormField(definition.key, book.columns[definition.key].map { formValue(definition, $0) } ?? ""))
        }
        fields.append(FormField("detail_view", "on"))
        fields.removeAll { formOmits.contains($0.name) }
        return BookEditForm(bookID: book.id, fields: fields, identifiers: book.identifiers, customColumns: columnDefinitions)
    }

    func snapshot(bookID: Int, titleHints: [String], includeForm: Bool) async throws -> BookSnapshot {
        try lock.withLock {
            _reads += 1
            guard let book = _books[bookID] else { throw CWAError.rejected("The book is no longer on the server.") }
            let details = RemoteBookDetails(id: book.id, uuid: book.uuid, pubdate: book.pubdate?.date, rating: book.rating,
                                            lastModified: book.lastModified, formats: [], languageCodes: ["eng"],
                                            tags: book.tags, authors: book.authors)
            return BookSnapshot(listing: listing(book), details: details, form: includeForm ? form(book) : nil)
        }
    }

    func book(id: Int, titleHints: [String]) async throws -> RemoteBook? {
        lock.withLock {
            _reads += 1
            return _books[id].map(listing)
        }
    }

    // MARK: - Writes

    private func write(_ route: String, bookID: Int?, _ apply: (inout Book) throws -> Void) throws {
        try lock.withLock {
            _writes.append(route)
            if let failure = failures.removeValue(forKey: route) { throw failure }
            // Any write that reaches the database commits what an earlier request left open.
            for (id, text) in _uncommittedComments where (_books[id]?.comments ?? "").isEmpty { _books[id]?.comments = text }
            _uncommittedComments = [:]
            if let bookID {
                guard var book = _books[bookID] else { throw CWAError.rejected("Book not found") }
                try apply(&book)
                book.lastModified = book.lastModified.addingTimeInterval(1)
                afterWrite?(route, &book)
                _books[bookID] = book
            }
            if let failure = saveThenFail.removeValue(forKey: route) { throw failure }
            if let failure = _afterCommit { _afterCommit = nil; throw failure }
        }
    }

    static func authorSort(_ authors: [String]) -> String {
        authors.map { name in
            let parts = name.split(separator: " ")
            // Like CWA's get_sorted_author: a name with a comma is already in sort form.
            guard parts.count > 1, !name.contains(","), let last = parts.last else { return name }
            return "\(last), \(parts.dropLast().joined(separator: " "))"
        }.joined(separator: " & ")
    }

    func editField(_ field: BookField, bookID: Int, value: String, recomputeSort: Bool) async throws -> FieldEditResult {
        var pendingComment: (Int, String)?
        defer { if let (id, text) = pendingComment { lock.withLock { _uncommittedComments[id] = text } } }
        return try editField(field, bookID: bookID, value: value, recomputeSort: recomputeSort, pendingComment: &pendingComment)
    }

    private func editField(_ field: BookField, bookID: Int, value: String, recomputeSort: Bool,
                           pendingComment: inout (Int, String)?) throws -> FieldEditResult {
        try write(field.rawValue, bookID: bookID) { book in
            switch field {
            case .title:
                book.title = value
                if recomputeSort { book.titleSort = value }
            case .titleSort: book.titleSort = value
            case .authors:
                book.authors = value.split(separator: "&").map { $0.trimmingCharacters(in: .whitespaces) }
                if recomputeSort { book.authorSort = Self.authorSort(book.authors) }
            case .authorSort: book.authorSort = value
            case .series: book.series = value.isEmpty ? nil : value
            case .seriesIndex: book.seriesIndex = Double(value) ?? book.seriesIndex
            case .tags: book.tags = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case .publishers: book.publisher = value.isEmpty ? nil : value
            case .languages:
                // Like CWA: the known names are committed, the unknown ones dropped and reported;
                // with no known name the languages are cleared (API_NOTES §15).
                let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let known = names.compactMap { name in knownLanguages.first { $0.lowercased() == name.lowercased() } }
                let unknown = names.filter { name in !knownLanguages.contains { $0.lowercased() == name.lowercased() } }
                book.languages = known
                if !unknown.isEmpty {
                    _afterCommit = CWAError.rejected("Invalid languages in request: \(unknown.map { $0.lowercased() }.joined(separator: ", "))")
                }
            case .comments:
                if quirks.firstDescriptionUncommitted, (book.comments ?? "").isEmpty, !value.isEmpty {
                    // CWA 4.0.8: IndexError before the commit.
                    pendingComment = (bookID, value)
                    throw CWAError.server(status: 500, message: nil)
                }
                book.comments = value.isEmpty ? nil : value
            case .rating: book.rating = value.isEmpty ? nil : Int((Double(value) ?? 0) * 2)
            }
        }
        return FieldEditResult(newValue: value)
    }

    func editCustomColumn(key: String, bookID: Int, value: String) async throws -> FieldEditResult {
        try write(key, bookID: bookID) { book in applyColumn(key, sent: value, to: &book) }
        return FieldEditResult(newValue: value)
    }

    func submitEditForm(_ submission: EditFormSubmission) async throws -> EditFormResponse {
        try write("form", bookID: submission.bookID) { book in
            let value = { (name: String) in submission.value(of: name) ?? "" }
            book.title = value("title")
            let authors = value("authors").split(separator: "&").map { $0.trimmingCharacters(in: .whitespaces) }
            if quirks.formRecomputesAuthorSort || authors != book.authors {
                book.authorSort = Self.authorSort(authors) // 4.0.8: always recomputed by the form
            }
            book.authors = authors
            if quirks.formSplitsCommaTags || value("tags") != book.tags.joined(separator: ", ") {
                book.tags = value("tags").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } // a fixed server keeps tags it was sent back unchanged, commas included
            book.series = value("series").isEmpty ? nil : value("series")
            book.seriesIndex = Double(value("series_index")) ?? 1
            book.rating = value("rating").isEmpty ? nil : Int((Double(value("rating")) ?? 0) * 2)
            book.pubdate = PublicationDate(formValue: value("pubdate"))
            book.publisher = value("publisher").isEmpty ? nil : value("publisher")
            book.comments = value("comments").isEmpty ? nil : value("comments")
            var identifiers: [BookIdentifier] = []
            for field in submission.fields where field.name.hasPrefix("identifier-type-") {
                let suffix = field.name.dropFirst("identifier-type-".count)
                identifiers.append(BookIdentifier(type: field.value, value: value("identifier-val-\(suffix)")))
            }
            book.identifiers = identifiers
            for definition in columnDefinitions {
                if let sent = submission.value(of: definition.key) { applyColumn(definition.key, sent: sent, to: &book) }
            }
            if submission.cover != nil || !value("cover_url").isEmpty { book.hasCover = true }
        }
        return EditFormResponse(flashes: [FlashMessage(category: .success, text: "Metadata successfully updated")])
    }

    func toggleRead(bookID: Int) async throws {
        guard hasToggleRoutes else { throw CWAError.server(status: 404, message: nil) }
        try write("toggleRead", bookID: bookID) { book in
            book.isRead.toggle()
            book.hasReadRecord = true
        }
    }

    func toggleArchived(bookID: Int) async throws {
        guard hasToggleRoutes else { throw CWAError.server(status: 404, message: nil) }
        try write("toggleArchived", bookID: bookID) { $0.isArchived.toggle() }
    }

    func editBookState(_ field: BookStateField, bookID: Int, value: Bool) async throws {
        try write(field.rawValue, bookID: bookID) { book in
            switch (field, quirks.stateValueRoutesToggle) {
            case (.readStatus, true):
                // 4.0.8: a book without a read record becomes read whatever was sent.
                book.isRead = book.hasReadRecord ? value : true
                book.hasReadRecord = true
            case (.readStatus, false):
                book.isRead = value
                book.hasReadRecord = true
            case (.isArchived, true):
                book.isArchived = value ? true : !book.isArchived // 4.0.8: anything but "True" toggles
            case (.isArchived, false):
                book.isArchived = value
            }
        }
    }

    // MARK: - Shelves

    func addBook(_ bookID: Int, toShelf shelfID: Int) async throws -> ShelfMembershipResult {
        var result = ShelfMembershipResult.changed
        try write("shelfAdd", bookID: nil) { _ in }
        lock.withLock {
            guard let index = _shelves.firstIndex(where: { $0.shelf.id == shelfID }) else { return }
            if _shelves[index].books.contains(bookID) { result = .alreadyInState } else { _shelves[index].books.append(bookID) }
        }
        return result
    }

    func removeBook(_ bookID: Int, fromShelf shelfID: Int) async throws -> ShelfMembershipResult {
        var result = ShelfMembershipResult.alreadyInState
        try write("shelfRemove", bookID: nil) { _ in }
        lock.withLock {
            guard let index = _shelves.firstIndex(where: { $0.shelf.id == shelfID }) else { return }
            if _shelves[index].books.contains(bookID) {
                _shelves[index].books.removeAll { $0 == bookID }
                result = .changed
            }
        }
        return result
    }

    func shelfFormOptions() async throws -> ShelfFormOptions {
        ShelfFormOptions(canEditPublicShelves: true, offersKoboSync: false)
    }

    func shelfSettings(shelfID: Int) async throws -> ShelfSettings {
        try lock.withLock {
            guard let shelf = _shelves.first(where: { $0.shelf.id == shelfID })?.shelf else { throw CWAError.forbidden }
            return ShelfSettings(name: shelf.name, isPublic: shelf.isPublic, koboSync: nil)
        }
    }

    func createShelf(_ settings: ShelfSettings) async throws -> Int {
        try write("shelfCreate", bookID: nil) { _ in }
        return lock.withLock {
            let id = (_shelves.map(\.shelf.id).max() ?? 0) + 1
            _shelves.append((shelf: RemoteShelf(id: id, kind: .regular, name: settings.name, isPublic: settings.isPublic), books: []))
            return id
        }
    }

    func updateShelf(_ shelfID: Int, settings: ShelfSettings) async throws {
        try write("shelfUpdate", bookID: nil) { _ in }
        lock.withLock {
            guard let index = _shelves.firstIndex(where: { $0.shelf.id == shelfID }) else { return }
            _shelves[index].shelf.name = settings.name
            _shelves[index].shelf.isPublic = settings.isPublic
        }
    }

    func deleteShelf(_ shelfID: Int) async throws {
        try write("shelfDelete", bookID: nil) { _ in }
        lock.withLock { _shelves.removeAll { $0.shelf.id == shelfID } }
    }

    /// Like `/get_languages_json`: names starting with the query first, then containing it, five at most.
    func languageNames(matching query: String) async throws -> [String] {
        let q = query.lowercased()
        lock.withLock { _languageQueries.append(query) }
        let starting = knownLanguages.filter { $0.lowercased().hasPrefix(q) }
        let containing = knownLanguages.filter { $0.lowercased().contains(q) && !$0.lowercased().hasPrefix(q) }
        return Array((starting + containing).prefix(5))
    }

    var languageQueries: [String] { lock.withLock { _languageQueries } }

    func fetchShelves() async throws -> [RemoteShelf] {
        lock.withLock { _shelves.map(\.shelf) }
    }

    func fetchShelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry] {
        let ids = lock.withLock { _shelves.first { $0.shelf.id == shelf.id }?.books ?? [] }
        return ids.compactMap { id in
            let book = self.book(id)
            guard !book.isArchived else { return nil } // the feed omits archived books
            return StubRemote.opdsEntry(for: listing(book), withID: true)
        }
    }
}
