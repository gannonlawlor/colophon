import Foundation
import GRDB

/// One row of a book list: everything a list or grid cell shows.
public struct BookListItem: Sendable, Hashable, Identifiable {
    /// Calibre book id.
    public var id: Int
    public var uuid: String
    public var title: String
    public var titleSort: String
    /// Authors joined with `" & "`.
    public var authors: String
    public var authorSort: String
    public var seriesName: String?
    public var seriesIndex: Double?
    public var dateAdded: Date
    public var hasCover: Bool
    public var isRead: Bool
    public var isArchived: Bool
    /// 0–10 (calibre scale), `nil` when unrated or not yet enriched.
    public var rating: Int?
    public var pubdate: Date?

    static let columns = """
        book.id, book.uuid, book.title, book.titleSort, book.authorsDisplay, book.authorSort,
        series.name AS seriesName, book.seriesIndex, book.dateAdded, book.hasCover, book.isRead,
        book.isArchived, book.rating, book.pubdate
        """

    init(row: Row) {
        id = row["id"]
        uuid = row["uuid"]
        title = row["title"]
        titleSort = row["titleSort"]
        authors = row["authorsDisplay"]
        authorSort = row["authorSort"]
        seriesName = row["seriesName"]
        seriesIndex = row["seriesIndex"]
        dateAdded = row["dateAdded"]
        hasCover = row["hasCover"]
        isRead = row["isRead"]
        isArchived = row["isArchived"]
        rating = row["rating"]
        pubdate = row["pubdate"]
    }
}

/// A related value (author, tag, series, publisher, language) with its local id.
public struct NamedValue: Sendable, Hashable, Identifiable {
    /// Local row id; stable while the value exists. Use it in `BookFilter`.
    public var id: Int64
    public var name: String

    public init(id: Int64, name: String) {
        self.id = id
        self.name = name
    }
}

/// A file format with its approximate size.
public struct BookFormatInfo: Sendable, Hashable {
    public var format: String
    /// Approximate: CWA does not update recorded sizes after metadata edits.
    public var size: Int64?
    public var modified: Date?
}

/// A book identifier (`isbn`, `goodreads`, …).
public struct IdentifierInfo: Sendable, Hashable {
    public var type: String
    public var value: String
}

/// A stored custom column value.
public struct CustomColumnInfo: Sendable, Hashable {
    public var key: String
    public var label: String?
    public var value: String
}

/// A shelf with its book count.
public struct ShelfSummary: Sendable, Hashable, Identifiable {
    /// Local id (use with `BookFilter.shelfID`).
    public var id: Int64
    public var serverID: Int
    public var kind: ShelfKind
    public var name: String
    public var isPublic: Bool
    public var icon: String?
    /// Books stored on the shelf (archived books are omitted by the server's feed).
    public var bookCount: Int
}

/// When each enrichment source last filled a book.
public struct EnrichmentStatus: Sendable, Hashable {
    public var opdsAt: Date?
    public var detailsAt: Date?
    public var identifiersAt: Date?
}

/// Everything the book detail screen shows.
public struct BookDetail: Sendable, Hashable, Identifiable {
    public var item: BookListItem
    public var id: Int { item.id }
    /// Sanitised HTML description.
    public var comments: String?
    public var isbn: String?
    public var path: String
    public var fileCount: Int
    public var lastModified: Date?
    public var authors: [NamedValue]
    public var series: NamedValue?
    public var tags: [NamedValue]
    public var publishers: [NamedValue]
    public var languages: [NamedValue]
    public var formats: [BookFormatInfo]
    public var identifiers: [IdentifierInfo]
    public var shelves: [ShelfSummary]
    public var customColumns: [CustomColumnInfo]
    public var enrichment: EnrichmentStatus
}

/// A value offered in a filter picker, with the number of books that have it.
public struct FacetValue: Sendable, Hashable, Identifiable {
    /// Local id for author/series/tag/language/publisher; `nil` for formats (filter by `name`).
    public var valueID: Int64?
    public var name: String
    public var bookCount: Int
    public var id: String { valueID.map(String.init) ?? name }
}

/// Facets available for filter pickers.
public enum FacetKind: String, Sendable, CaseIterable {
    case author, series, tag, language, publisher, format
}

/// Books added on one calendar day.
public struct RecentlyAddedSection: Sendable, Hashable, Identifiable {
    /// Start of the day in the calendar used for grouping.
    public var day: Date
    public var books: [BookListItem]
    public var id: Date { day }
}
