import Foundation
import GRDB

/// Queries for windowed book lists (Phase 2).
///
/// A list screen observes the ordered ids of everything matching its query
/// (`observeBookIDs(matching:)`: a few bytes per book, so thousands are cheap) and loads the
/// rows it is about to show in small pages with `books(ids:)`. Rows are never all in memory,
/// every cell has a stable identity (the book id) from the start, and the list knows its exact
/// length, so cells can reserve their final size before their row arrives.
extension LibraryStore {
    /// Ids of every book matching `query`, in its sort order.
    public func bookIDs(matching query: BookQuery) throws -> [Int] {
        try writer.read { db in try Self.bookIDs(db, query: query) }
    }

    /// List rows for `ids`, in the order of `ids`; ids that are not stored are skipped.
    public func books(ids: [Int]) throws -> [BookListItem] {
        try writer.read { db in try Self.books(db, ids: ids) }
    }

    /// Number of books whose date added is after `date` (archived included).
    public func bookCount(addedAfter date: Date) throws -> Int {
        try writer.read { db in try Self.bookCount(db, addedAfter: date) }
    }

    /// The date the newest stored book was added, `nil` for an empty library.
    public func newestDateAdded() throws -> Date? {
        try writer.read { db in try Date.fetchOne(db, sql: "SELECT MAX(dateAdded) FROM book") }
    }

    // MARK: - Implementations

    static func bookIDs(_ db: Database, query: BookQuery) throws -> [Int] {
        guard let condition = query.whereClause() else { return [] }
        let join = query.sort == .series ? "LEFT JOIN series ON series.id = book.seriesId" : ""
        let sql: SQL = """
            SELECT book.id FROM book \(sql: join)
            WHERE \(condition)
            ORDER BY \(sql: query.orderClause())
            """
        return try SQLRequest<Int>(literal: sql).fetchAll(db)
    }

    static func books(_ db: Database, ids: [Int]) throws -> [BookListItem] {
        guard !ids.isEmpty else { return [] }
        let rows = try Row.fetchAll(db, sql: """
            SELECT \(BookListItem.columns) FROM book LEFT JOIN series ON series.id = book.seriesId
            WHERE book.id IN \(sqlList(ids))
            """).map(BookListItem.init(row:))
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    static func bookCount(_ db: Database, addedAfter date: Date) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM book WHERE dateAdded > ?", arguments: [date]) ?? 0
    }
}

extension LibraryStore {
    /// Ordered ids of the books matching `query`; yields again after every change to the library
    /// (even when the ids are unchanged, so a list can reload the rows it shows).
    public func observeBookIDs(matching query: BookQuery) -> AsyncThrowingStream<[Int], any Error> {
        observe { db in try Self.bookIDs(db, query: query) }
    }

    /// Number of books added after `date`.
    public func observeBookCount(addedAfter date: Date) -> AsyncThrowingStream<Int, any Error> {
        observe { db in try Self.bookCount(db, addedAfter: date) }
    }
}

/// A book's cover identity: enough to fetch or look up a cached thumbnail.
public struct CoverReference: Sendable, Hashable {
    public var id: Int
    public var hasCover: Bool
    public var lastModified: Date?

    public init(id: Int, hasCover: Bool, lastModified: Date?) {
        self.id = id
        self.hasCover = hasCover
        self.lastModified = lastModified
    }
}

extension LibraryStore {
    /// Every book's cover identity, newest first (offline cover pre-caching).
    public func coverReferences() throws -> [CoverReference] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT id, hasCover, lastModified FROM book ORDER BY dateAdded DESC, id DESC")
                .map { CoverReference(id: $0["id"], hasCover: $0["hasCover"], lastModified: $0["lastModified"]) }
        }
    }
}

extension LibraryStore {
    /// Tag names per book, in the book's tag order (Spotlight keywords).
    public func tagNames(bookIDs: [Int]) throws -> [Int: [String]] {
        guard !bookIDs.isEmpty else { return [:] }
        return try writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT bookTag.bookId, tag.name FROM bookTag JOIN tag ON tag.id = bookTag.tagId
                WHERE bookTag.bookId IN (\(bookIDs.map { _ in "?" }.joined(separator: ",")))
                ORDER BY bookTag.bookId, bookTag.position
                """, arguments: StatementArguments(bookIDs))
            var result: [Int: [String]] = [:]
            for row in rows {
                result[row["bookId"], default: []].append(row["name"])
            }
            return result
        }
    }
}
