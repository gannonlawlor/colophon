import Foundation
import GRDB

/// What the Home screen shows besides reading progress: favorited books, the newest books, the
/// series that last gained a book, and the most used tags with a few books each. Archived books
/// are left out everywhere, as in the library's default view.
public struct HomeOverview: Sendable, Hashable {
    /// Stored books, archived included (0: the library is empty).
    public var totalBooks: Int
    /// The user's private Favorites shelf (`nil` when none exists).
    public var favoritesShelf: ShelfSummary?
    /// Non-archived books on `favoritesShelf`, in shelf order.
    public var favorites: [BookListItem]
    /// Newest first.
    public var recentlyAdded: [BookListItem]
    /// Most recently extended first.
    public var series: [HomeSeries]
    /// Most used first.
    public var tags: [HomeTagShelf]

    public init(totalBooks: Int = 0, favoritesShelf: ShelfSummary? = nil, favorites: [BookListItem] = [],
                recentlyAdded: [BookListItem] = [], series: [HomeSeries] = [], tags: [HomeTagShelf] = []) {
        self.totalBooks = totalBooks
        self.favoritesShelf = favoritesShelf
        self.favorites = favorites
        self.recentlyAdded = recentlyAdded
        self.series = series
        self.tags = tags
    }

    public static let empty = HomeOverview()
}

/// A series on the Home screen, shown by its first book's cover.
public struct HomeSeries: Sendable, Hashable, Identifiable {
    public var series: NamedValue
    /// Books of the series in the library (archived ones not counted).
    public var bookCount: Int
    /// The first book in reading order.
    public var firstBook: BookListItem
    public var id: Int64 { series.id }

    public init(series: NamedValue, bookCount: Int, firstBook: BookListItem) {
        self.series = series
        self.bookCount = bookCount
        self.firstBook = firstBook
    }
}

/// One of the library's most used tags with a handful of its books.
public struct HomeTagShelf: Sendable, Hashable, Identifiable {
    public var tag: NamedValue
    /// Books with the tag (archived ones not counted).
    public var bookCount: Int
    public var books: [BookListItem]
    public var id: Int64 { tag.id }

    public init(tag: NamedValue, bookCount: Int, books: [BookListItem]) {
        self.tag = tag
        self.bookCount = bookCount
        self.books = books
    }
}

/// How much of each section `homeOverview` loads.
public struct HomeOverviewLimits: Sendable, Hashable {
    public var favorites = 20
    public var recentlyAdded = 20
    public var series = 12
    public var tags = 3
    public var booksPerTag = 12

    public init() {}
}

extension LibraryStore {
    /// The Home screen's sections in one read.
    ///
    /// A tag's books are a pick, not a ranking: unread books first, in an order fixed by
    /// `seed`. Pass a value that changes once a day and the pick changes with it, while staying
    /// put between refreshes.
    public func homeOverview(seed: Int = 0, limits: HomeOverviewLimits = HomeOverviewLimits()) throws -> HomeOverview {
        try writer.read { db in try Self.homeOverview(db, seed: seed, limits: limits) }
    }

    /// `homeOverview`, again after every change to the library.
    public func observeHomeOverview(seed: Int = 0, limits: HomeOverviewLimits = HomeOverviewLimits()) -> AsyncThrowingStream<HomeOverview, any Error> {
        observe { db in try Self.homeOverview(db, seed: seed, limits: limits) }
    }

    static func homeOverview(_ db: Database, seed: Int, limits: HomeOverviewLimits) throws -> HomeOverview {
        var overview = HomeOverview(totalBooks: try totalBookCount(db))
        guard overview.totalBooks > 0 else { return overview }
        let from = "FROM book LEFT JOIN series ON series.id = book.seriesId"

        if let favoritesShelf = try favoritesShelf(db) {
            overview.favoritesShelf = favoritesShelf
            overview.favorites = try Row.fetchAll(db, sql: """
                SELECT \(BookListItem.columns)
                FROM shelfBook JOIN book ON book.id = shelfBook.bookId LEFT JOIN series ON series.id = book.seriesId
                WHERE shelfBook.shelfId = ? AND book.isArchived = 0
                ORDER BY shelfBook.position, book.id LIMIT ?
                """, arguments: [favoritesShelf.id, limits.favorites]).map(BookListItem.init(row:))
        }

        overview.recentlyAdded = try Row.fetchAll(db, sql: """
            SELECT \(BookListItem.columns) \(from)
            WHERE book.isArchived = 0
            ORDER BY book.dateAdded DESC, book.id DESC LIMIT ?
            """, arguments: [limits.recentlyAdded]).map(BookListItem.init(row:))

        let seriesRows = try Row.fetchAll(db, sql: """
            SELECT series.id, series.name, COUNT(*) AS n, MAX(book.dateAdded) AS latest
            FROM book JOIN series ON series.id = book.seriesId
            WHERE book.isArchived = 0
            GROUP BY series.id
            ORDER BY latest DESC, series.id DESC LIMIT ?
            """, arguments: [limits.series])
        for row in seriesRows {
            let id: Int64 = row["id"]
            guard let first = try Row.fetchOne(db, sql: """
                SELECT \(BookListItem.columns) \(from)
                WHERE book.seriesId = ? AND book.isArchived = 0
                ORDER BY book.seriesIndex IS NULL, book.seriesIndex, book.id LIMIT 1
                """, arguments: [id]) else { continue }
            overview.series.append(HomeSeries(series: NamedValue(id: id, name: row["name"]), bookCount: row["n"],
                                              firstBook: BookListItem(row: first)))
        }

        let tagRows = try Row.fetchAll(db, sql: """
            SELECT tag.id, tag.name, COUNT(*) AS n
            FROM tag JOIN bookTag ON bookTag.tagId = tag.id JOIN book ON book.id = bookTag.bookId
            WHERE book.isArchived = 0
            GROUP BY tag.id
            ORDER BY n DESC, tag.name COLLATE NOCASE, tag.id LIMIT ?
            """, arguments: [limits.tags])
        // Ids scattered around a ring by a fixed multiplier; the seed turns the ring, so each
        // seed starts the pick somewhere else.
        let turn = (abs(seed) % 9_973) * 7_919 % 9_973
        for row in tagRows {
            let id: Int64 = row["id"]
            let books = try Row.fetchAll(db, sql: """
                SELECT \(BookListItem.columns)
                FROM bookTag JOIN book ON book.id = bookTag.bookId LEFT JOIN series ON series.id = book.seriesId
                WHERE bookTag.tagId = ? AND book.isArchived = 0
                ORDER BY book.isRead, (book.id * 2654435761 + ?) % 9973, book.id LIMIT ?
                """, arguments: [id, turn, limits.booksPerTag]).map(BookListItem.init(row:))
            guard !books.isEmpty else { continue }
            overview.tags.append(HomeTagShelf(tag: NamedValue(id: id, name: row["name"]), bookCount: row["n"], books: books))
        }
        return overview
    }
}
