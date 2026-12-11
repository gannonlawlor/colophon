import CWAClient
import Foundation
@testable import LibrarySync

/// An in-memory server for sync tests: books in newest-first order, details per uuid, shelves.
final class StubRemote: LibraryRemote, @unchecked Sendable {
    private let lock = NSLock()
    private var _books: [RemoteBook] = []
    private var _ratings: [String: Int] = [:]
    private var _shelves: [(RemoteShelf, [OPDSBookEntry])] = []
    private var _listOffsets: [Int] = []
    private var _detailUUIDs: [String] = []
    private var _opdsCalls = 0
    private var inFlight = 0
    private var _maxInFlight = 0
    /// Throw on the list page with this offset.
    var failListAtOffset: Int?
    /// Throw after this many successful details fetches.
    var failDetailsAfter: Int?
    /// Overrides the `total` the listing reports.
    var reportedTotal: Int?
    var opdsPageSize = 3
    /// Tags the OPDS feed gives instead of the listing's (the listing splits a comma tag).
    var opdsTags: [String: [String]] = [:]
    var detailsDelay: Duration = .zero
    /// False: a browser sign-in (no OPDS or `/ajax/book`; details come from the book pages).
    var feeds = true
    private var _pageDetailIDs: [Int] = []
    var pageDetailIDs: [Int] { lock.withLock { _pageDetailIDs } }
    var supportsFeeds: Bool { feeds }

    struct Failure: Error {}

    init(books: [RemoteBook]) {
        _books = books
    }

    var books: [RemoteBook] {
        get { lock.withLock { _books } }
        set { lock.withLock { _books = newValue } }
    }
    var listOffsets: [Int] { lock.withLock { _listOffsets } }
    var detailUUIDs: [String] { lock.withLock { _detailUUIDs } }
    var opdsCalls: Int { lock.withLock { _opdsCalls } }
    var maxInFlight: Int { lock.withLock { _maxInFlight } }

    func setRating(_ rating: Int, uuid: String) {
        lock.withLock { _ratings[uuid] = rating }
    }

    func setShelves(_ shelves: [(RemoteShelf, [OPDSBookEntry])]) {
        lock.withLock { _shelves = shelves }
    }

    func resetCounters() {
        lock.withLock {
            _listOffsets = []
            _detailUUIDs = []
            _opdsCalls = 0
            _maxInFlight = 0
        }
    }

    func fetchListPage(offset: Int, limit: Int) async throws -> BookListPage {
        try lock.withLock {
            _listOffsets.append(offset)
            if failListAtOffset == offset { throw Failure() }
            let slice = Array(_books.dropFirst(offset).prefix(limit))
            return BookListPage(total: reportedTotal ?? _books.count, totalNotFiltered: _books.count, books: slice)
        }
    }

    func fetchOPDSPage(offset: Int) async throws -> OPDSBookPage {
        lock.withLock {
            _opdsCalls += 1
            let visible = _books.filter { !$0.isArchived }
            let slice = Array(visible.dropFirst(offset).prefix(opdsPageSize))
            let entries = slice.enumerated().map { index, book in
                var book = book
                if let tags = opdsTags[book.uuid] { book.tags = tags }
                return Self.opdsEntry(for: book, withID: index % 2 == 0) // half resolve by uuid only
            }
            return OPDSBookPage(books: entries, entryCount: entries.count, hasNextLink: false)
        }
    }

    func fetchDetails(uuid: String) async throws -> RemoteBookDetails? {
        let book: RemoteBook? = try lock.withLock {
            if let limit = failDetailsAfter, _detailUUIDs.count >= limit { throw Failure() }
            _detailUUIDs.append(uuid)
            inFlight += 1
            _maxInFlight = max(_maxInFlight, inFlight)
            return _books.first { $0.uuid == uuid }
        }
        if detailsDelay > .zero { try? await Task.sleep(for: detailsDelay) }
        return lock.withLock {
            inFlight -= 1
            guard let book else { return nil }
            return RemoteBookDetails(
                id: book.id, uuid: book.uuid, pubdate: Date(timeIntervalSince1970: 0), rating: _ratings[uuid],
                lastModified: book.dateAdded, formats: [RemoteFormat(format: "EPUB", size: 100, modified: nil)],
                languageCodes: ["eng"], tags: book.tags, authors: book.authors
            )
        }
    }

    func fetchPageDetails(bookID: Int) async throws -> RemoteBookDetails? {
        lock.withLock {
            _pageDetailIDs.append(bookID)
            guard let book = _books.first(where: { $0.id == bookID }) else { return nil }
            return RemoteBookDetails(id: book.id, uuid: book.uuid, pubdate: nil, rating: _ratings[book.uuid], lastModified: nil,
                                     formats: [RemoteFormat(format: "EPUB", size: 1434, modified: nil)],
                                     languageCodes: [], tags: book.tags, authors: book.authors)
        }
    }

    func fetchShelves() async throws -> [RemoteShelf] {
        lock.withLock { _shelves.map(\.0) }
    }

    func fetchShelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry] {
        lock.withLock { _shelves.first { $0.0 == shelf }?.1 ?? [] }
    }

    /// Builds an OPDS entry through the real parser, so the test exercises the same mapping.
    static func opdsEntry(for book: RemoteBook, withID: Bool) -> OPDSBookEntry {
        let link = withID
            ? OPDSLink(rel: "http://opds-spec.org/acquisition", href: "/opds/download/\(book.id)/epub/", type: "application/epub+zip", length: 1234, mtime: nil)
            : OPDSLink(rel: "alternate", href: "/book", type: nil, length: nil, mtime: nil)
        let entry = OPDSEntry(id: "urn:uuid:\(book.uuid)", title: book.title, authors: book.authors,
                              published: "1900-01-01T00:00:00+00:00", updated: nil, languages: ["eng"],
                              categories: book.tags.map { OPDSCategory(scheme: "http://www.bisg.org/standards/bisac_subject/index.html", term: $0, label: $0) },
                              summary: nil, links: [link])
        guard let parsed = OPDSBookEntry(entry: entry) else { preconditionFailure("valid entry") }
        return parsed
    }

    static func book(_ id: Int, daysAgo: Int, archived: Bool = false, title: String? = nil) -> RemoteBook {
        RemoteBook(
            id: id, uuid: "uuid-\(id)", title: title ?? "Book \(id)", titleSort: title ?? "Book \(id)",
            authors: ["Author \(id % 3)"], authorSort: "Author \(id % 3)", series: nil, seriesIndex: nil,
            tags: ["Tag \(id % 2)"], publishers: [], languages: ["English"], comments: nil, hasCover: true,
            isbn: nil, dateAdded: Date(timeIntervalSince1970: 1_796_000_000 - Double(daysAgo) * 86_400), path: "",
            isArchived: archived, isRead: false, fileCount: 1, customColumns: []
        )
    }

    /// `count` books, newest (highest id) first.
    static func library(_ count: Int) -> [RemoteBook] {
        (1...count).reversed().map { book($0, daysAgo: count - $0) }
    }
}
