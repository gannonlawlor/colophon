import CWAClient
import Foundation
import LibraryStore

/// The server calls the sync engine needs. `CWAClient` conforms; tests substitute a stub.
public protocol LibraryRemote: Sendable {
    /// One `/ajax/listbooks` page, newest first.
    func fetchListPage(offset: Int, limit: Int) async throws -> BookListPage
    /// One page of the OPDS "new" feed (formats, sizes, publication dates).
    func fetchOPDSPage(offset: Int) async throws -> OPDSBookPage
    /// `/ajax/book/<uuid>`; `nil` when the server does not know the book.
    func fetchDetails(uuid: String) async throws -> RemoteBookDetails?
    /// Regular and magic shelves.
    func fetchShelves() async throws -> [RemoteShelf]
    /// The books on a shelf.
    func fetchShelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry]
    /// Whether the OPDS and details routes (HTTP Basic) can be used; false for a profile signed in
    /// with the browser (no password). The sync then skips those passes.
    var supportsFeeds: Bool { get }
    /// Whether `/ajax/book/<uuid>` can be used for details; otherwise the details pass reads
    /// book pages (`fetchPageDetails`). False without HTTP Basic, or when the server lacks the
    /// route (`ServerCapabilities.bookDetailsRoute`).
    var supportsDetailsRoute: Bool { get }
    /// A book's details from its HTML page, used instead of `fetchDetails` when
    /// `supportsDetailsRoute` is false.
    func fetchPageDetails(bookID: Int) async throws -> RemoteBookDetails?
    /// The account's locale ("de", "pt_BR"), which decides the language names the server lists
    /// and accepts; `nil` when it cannot be told.
    func fetchAccountLocale() async throws -> String?
}

extension LibraryRemote {
    public var supportsFeeds: Bool { true }
    public var supportsDetailsRoute: Bool { supportsFeeds }
    public func fetchPageDetails(bookID: Int) async throws -> RemoteBookDetails? { nil }
    public func fetchAccountLocale() async throws -> String? { nil }
}

extension CWAClient: LibraryRemote {
    public func fetchListPage(offset: Int, limit: Int) async throws -> BookListPage {
        try await listBooks(offset: offset, limit: limit)
    }

    public func fetchOPDSPage(offset: Int) async throws -> OPDSBookPage {
        try await opdsBooks(offset: offset)
    }

    public func fetchDetails(uuid: String) async throws -> RemoteBookDetails? {
        try await bookDetails(uuid: uuid)
    }

    public func fetchPageDetails(bookID: Int) async throws -> RemoteBookDetails? {
        try await pageDetails(bookID: bookID)
    }

    public func fetchAccountLocale() async throws -> String? {
        try await accountLocale()
    }

    public func fetchShelves() async throws -> [RemoteShelf] {
        guard supportsFeeds else { return try await htmlShelves() }
        do {
            return try await shelves()
        } catch where !supportsFeeds { // just refused (a header sign-in on NextGen)
            return try await htmlShelves()
        }
    }

    public func fetchShelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry] {
        guard supportsFeeds else { return try await htmlShelfBooks(shelf) }
        do {
            return try await shelfBooks(shelf)
        } catch where !supportsFeeds {
            return try await htmlShelfBooks(shelf)
        }
    }
}

// MARK: - Mapping client models to store inputs

extension BookInput {
    /// Maps a listing row.
    public init(_ book: RemoteBook) {
        self.init(
            id: book.id, uuid: book.uuid, title: book.title, titleSort: book.titleSort, authors: book.authors,
            authorSort: book.authorSort, series: book.series, seriesIndex: book.seriesIndex, tags: book.tags,
            publishers: book.publishers, languages: book.languages, comments: book.comments, hasCover: book.hasCover,
            isbn: book.isbn, dateAdded: book.dateAdded, path: book.path, isArchived: book.isArchived,
            isRead: book.isRead, fileCount: book.fileCount,
            customColumns: book.customColumns.map { CustomColumnInput(key: $0.key, label: $0.label, value: $0.value) }
        )
    }
}

extension EnrichmentInput {
    /// Maps `/ajax/book` details.
    public init(_ details: RemoteBookDetails) {
        self.init(
            bookID: details.id, source: .details, pubdate: details.pubdate, rating: details.rating,
            lastModified: details.lastModified, formats: details.formats.map(FormatInput.init),
            exactTags: details.tags
        )
    }

    /// Maps an OPDS entry whose book id is known.
    init(_ entry: OPDSBookEntry, bookID: Int) {
        // The feed's categories carry each tag whole (a tag with a comma stays one tag), unlike
        // the listing's comma-joined `tags`. An entry without tag categories never clears the
        // listing's tags: a book without tags has none there either, and a feed that left them
        // out must not erase them.
        self.init(bookID: bookID, source: .opds, pubdate: entry.pubdate, formats: entry.formats.map(FormatInput.init),
                  exactTags: entry.tags.isEmpty ? nil : entry.tags, uuid: entry.uuid.isEmpty ? nil : entry.uuid)
    }
}

extension FormatInput {
    init(_ format: RemoteFormat) {
        self.init(format: format.format, size: format.size, modified: format.modified)
    }
}

extension ShelfKind {
    init(_ kind: RemoteShelf.Kind) {
        switch kind {
        case .regular: self = .regular
        case .magic: self = .magic
        }
    }
}
