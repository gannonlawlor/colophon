import AppIntents
import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import UniformTypeIdentifiers

/// The running app's model, for App Intents (set when the app starts; intents run in the app's
/// process).
@MainActor
enum IntentContext {
    static var model: AppModel?

    static func signedIn() throws -> AppModel {
        guard let model, model.route == .main || model.route == .initialSync else {
            throw IntentFailure("Open Colophon and sign in first.")
        }
        return model
    }

    /// For changes on the server: signed in and the server reachable.
    static func writable() throws -> AppModel {
        let model = try signedIn()
        if let reason = model.writeBlockReason { throw IntentFailure(reason) }
        return model
    }

    static func store() throws -> LibraryStore {
        guard let model else { throw IntentFailure("Open Colophon first.") }
        return model.store
    }
}

struct IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

// MARK: - Entities

struct BookEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Book"
    static let defaultQuery = BookEntityQuery()

    var id: Int
    @Property(title: "Title") var title: String
    @Property(title: "Authors") var authors: String
    @Property(title: "Series") var series: String?
    @Property(title: "Read") var isRead: Bool
    @Property(title: "Date Added") var dateAdded: Date

    init(_ book: BookListItem) {
        id = book.id
        title = book.title
        authors = book.authors
        series = book.seriesName
        isRead = book.isRead
        dateAdded = book.dateAdded
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(authors)")
    }
}

struct BookEntityQuery: EntityStringQuery {
    func entities(for identifiers: [Int]) async throws -> [BookEntity] {
        let store = try await IntentContext.store()
        return try store.books(ids: identifiers).map(BookEntity.init)
    }

    func entities(matching string: String) async throws -> [BookEntity] {
        let store = try await IntentContext.store()
        return try BookSearch.books(matching: string, store: store, limit: 25).map(BookEntity.init)
    }

    func suggestedEntities() async throws -> [BookEntity] {
        let store = try await IntentContext.store()
        return try BookSearch.recentlyAdded(store: store, count: 10).map(BookEntity.init)
    }
}

/// Library lookups shared by the intents (archived books are left out, as in the app).
enum BookSearch {
    static func books(matching text: String, store: LibraryStore, limit: Int) throws -> [BookListItem] {
        var query = BookQuery(sort: .title, ascending: true)
        query.searchText = text
        return try store.books(matching: query, limit: limit)
    }

    static func recentlyAdded(store: LibraryStore, count: Int) throws -> [BookListItem] {
        try store.books(matching: BookQuery(sort: .dateAdded, ascending: false), limit: count)
    }
}

/// A regular shelf (magic shelves are rules on the server and cannot take books).
struct ShelfEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Shelf"
    static let defaultQuery = ShelfEntityQuery()

    /// The server's shelf id.
    var id: Int
    @Property(title: "Name") var name: String
    @Property(title: "Books") var bookCount: Int

    init(_ shelf: ShelfSummary) {
        id = shelf.serverID
        name = shelf.name
        bookCount = shelf.bookCount
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(bookCount) books")
    }
}

struct ShelfEntityQuery: EntityStringQuery {
    private func regular() async throws -> [ShelfSummary] {
        try await IntentContext.store().shelves().filter { $0.kind == .regular }
    }

    func entities(for identifiers: [Int]) async throws -> [ShelfEntity] {
        try await regular().filter { identifiers.contains($0.serverID) }.map(ShelfEntity.init)
    }

    func entities(matching string: String) async throws -> [ShelfEntity] {
        try await regular().filter { $0.name.localizedStandardContains(string) }.map(ShelfEntity.init)
    }

    func suggestedEntities() async throws -> [ShelfEntity] {
        try await regular().map(ShelfEntity.init)
    }
}

// MARK: - Intents

struct SearchLibraryIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Library"
    static let description = IntentDescription("Finds books in your Colophon library by title, author, series, tag or description.")

    @Parameter(title: "Search For") var text: String

    func perform() async throws -> some IntentResult & ReturnsValue<[BookEntity]> & ProvidesDialog {
        let store = try await IntentContext.store()
        let books = try BookSearch.books(matching: text, store: store, limit: 25).map(BookEntity.init)
        let dialog: IntentDialog = books.isEmpty ? "No books match “\(text)”." : "Found \(books.count) books."
        return .result(value: books, dialog: dialog)
    }
}

struct GetRecentlyAddedIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Recently Added Books"
    static let description = IntentDescription("The newest books in your Colophon library.")

    @Parameter(title: "Number of Books", default: 5, inclusiveRange: (1, 25)) var count: Int

    func perform() async throws -> some IntentResult & ReturnsValue<[BookEntity]> {
        let store = try await IntentContext.store()
        return .result(value: try BookSearch.recentlyAdded(store: store, count: count).map(BookEntity.init))
    }
}

struct OpenBookIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Book"
    static let description = IntentDescription("Shows a book in Colophon.")
    static let openAppWhenRun = true

    @Parameter(title: "Book") var book: BookEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        try IntentContext.signedIn().navigator.openBook(book.id)
        return .result()
    }
}

/// Marks read or unread through the verified pipeline (read, toggle only if different, re-read).
@MainActor
private func setRead(_ value: Bool, _ book: BookEntity) async throws -> IntentDialog {
    let model = try IntentContext.writable()
    guard let editor = model.editor else { throw IntentFailure("Open Colophon and sign in first.") }
    do {
        _ = try await editor.set(.read, to: value, bookID: book.id, titleHints: [book.title])
    } catch {
        throw IntentFailure(AppModel.message(for: error))
    }
    return value ? "Marked “\(book.title)” as read." : "Marked “\(book.title)” as unread."
}

struct MarkReadIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark Book as Read"
    static let description = IntentDescription("Marks a book as read on your server.")

    @Parameter(title: "Book") var book: BookEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try await setRead(true, book))
    }
}

struct MarkUnreadIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark Book as Unread"
    static let description = IntentDescription("Marks a book as unread on your server.")

    @Parameter(title: "Book") var book: BookEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try await setRead(false, book))
    }
}

struct AddToShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Book to Shelf"
    static let description = IntentDescription("Adds a book to one of your shelves on the server.")

    @Parameter(title: "Book") var book: BookEntity
    @Parameter(title: "Shelf") var shelf: ShelfEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = try IntentContext.writable()
        guard let editor = model.shelfEditor,
              let summary = try model.store.shelves().first(where: { $0.serverID == shelf.id && $0.kind == .regular })
        else { throw IntentFailure("That shelf is not available.") }
        guard model.mayModify(summary) else {
            throw IntentFailure("Changing public shelves needs the shelf-editing permission on the server.")
        }
        do {
            try await editor.add(bookID: book.id, toShelf: summary)
        } catch {
            throw IntentFailure(LibraryActions.shelfMessage(for: error))
        }
        return .result(dialog: "Added “\(book.title)” to \(summary.name).")
    }
}

struct SendToEReaderIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Book to E-reader"
    static let description = IntentDescription("E-mails a book to the e-reader address in your server profile, in the best format it offers.")

    @Parameter(title: "Book") var book: BookEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = try IntentContext.writable()
        // Each run sends an e-mail: ask first.
        try await requestConfirmation(result: .result(dialog: "Send “\(book.title)” to your e-reader?"))
        let record = await model.send.sendToEReader(bookID: book.id, title: book.title)
        switch record.state {
        case .queued, .sent:
            return .result(dialog: "“\(book.title)” is on its way to your e-reader.")
        case .refused(let message), .failed(let message):
            throw IntentFailure(message)
        default:
            return .result(dialog: "Sent “\(book.title)”.")
        }
    }
}

struct UploadFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Upload Book File"
    static let description = IntentDescription("Uploads a book file (EPUB, PDF, MOBI…) to your library. The server imports it.")

    @Parameter(title: "File", supportedContentTypes: BookFileTypes.all) var file: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = try IntentContext.signedIn()
        guard model.serverInfo?.permissions.canUpload != false else {
            throw IntentFailure("Your account cannot upload books.")
        }
        let name = file.filename.isEmpty ? "Book.\(file.type?.preferredFilenameExtension ?? "epub")" : file.filename
        model.uploads.add(data: file.data, fileName: name)
        return .result(dialog: "Uploading “\(name)”. It appears in the library once the server has imported it.")
    }
}

// MARK: - Shortcuts

struct ColophonShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SearchLibraryIntent(), phrases: ["Search \(.applicationName)", "Find a book in \(.applicationName)"],
                    shortTitle: "Search Library", systemImageName: "magnifyingglass")
        AppShortcut(intent: GetRecentlyAddedIntent(), phrases: ["What's new in \(.applicationName)", "Recently added in \(.applicationName)"],
                    shortTitle: "Recently Added", systemImageName: "clock")
        AppShortcut(intent: OpenBookIntent(), phrases: ["Open \(\.$book) in \(.applicationName)", "Open a book in \(.applicationName)"],
                    shortTitle: "Open Book", systemImageName: "book")
        AppShortcut(intent: MarkReadIntent(), phrases: ["Mark \(\.$book) as read in \(.applicationName)", "Mark a book as read in \(.applicationName)"],
                    shortTitle: "Mark as Read", systemImageName: "checkmark.circle")
        AppShortcut(intent: SendToEReaderIntent(), phrases: ["Send \(\.$book) to my e-reader with \(.applicationName)", "Send a book to my e-reader with \(.applicationName)"],
                    shortTitle: "Send to E-reader", systemImageName: "paperplane")
    }
}
