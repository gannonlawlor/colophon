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
    /// Last change on the server, from per-book details (`nil` until enriched). Used to version
    /// cached covers, since the listing has no modification time.
    public var lastModified: Date?

    static let columns = """
        book.id, book.uuid, book.title, book.titleSort, book.authorsDisplay, book.authorSort,
        series.name AS seriesName, book.seriesIndex, book.dateAdded, book.hasCover, book.isRead,
        book.isArchived, book.rating, book.pubdate, book.lastModified
        """

    /// A row built in memory (previews, tests of code that only displays rows).
    public init(
        id: Int, uuid: String = "", title: String, titleSort: String? = nil, authors: String, authorSort: String? = nil,
        seriesName: String? = nil, seriesIndex: Double? = nil, dateAdded: Date = Date(), hasCover: Bool = true,
        isRead: Bool = false, isArchived: Bool = false, rating: Int? = nil, pubdate: Date? = nil, lastModified: Date? = nil
    ) {
        self.id = id
        self.uuid = uuid
        self.title = title
        self.titleSort = titleSort ?? title
        self.authors = authors
        self.authorSort = authorSort ?? authors
        self.seriesName = seriesName
        self.seriesIndex = seriesIndex
        self.dateAdded = dateAdded
        self.hasCover = hasCover
        self.isRead = isRead
        self.isArchived = isArchived
        self.rating = rating
        self.pubdate = pubdate
        self.lastModified = lastModified
    }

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
        lastModified = row["lastModified"]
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

    public init(id: Int64, serverID: Int, kind: ShelfKind, name: String, isPublic: Bool, icon: String?, bookCount: Int) {
        self.id = id
        self.serverID = serverID
        self.kind = kind
        self.name = name
        self.isPublic = isPublic
        self.icon = icon
        self.bookCount = bookCount
    }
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

    public init(valueID: Int64?, name: String, bookCount: Int) {
        self.valueID = valueID
        self.name = name
        self.bookCount = bookCount
    }
}

/// Facets available for filter pickers.
public enum FacetKind: String, Sendable, CaseIterable {
    case author, series, tag, language, publisher, format
}

/// Books added on one calendar day.
public struct RecentlyAddedSection: Sendable, Hashable, Identifiable {
    /// Start of the day in the calendar used for grouping.
    public var day: Date
    public var entries: [RecentlyAddedEntry]
    public var id: Date { day }
    public var books: [BookListItem] { entries.map(\.item) }

    public init(day: Date, entries: [RecentlyAddedEntry]) {
        self.day = day
        self.entries = entries
    }
}

/// A recently added book with the facts needed to show which metadata it lacks.
public struct RecentlyAddedEntry: Sendable, Hashable, Identifiable {
    public var item: BookListItem
    public var facts: MetadataFacts
    public var id: Int { item.id }

    public init(item: BookListItem, facts: MetadataFacts) {
        self.item = item
        self.facts = facts
    }
}

/// Raw completeness facts about one book. Which of them count as "missing" is the app's rule
/// (`MissingMetadata` in the app), not the store's.
public struct MetadataFacts: Sendable, Hashable {
    public var hasCover: Bool
    /// The description has visible text.
    public var hasDescription: Bool
    public var tagCount: Int
    public var hasSeries: Bool
    public var identifierCount: Int
    /// Identifiers load on demand; `false` means `identifierCount` is not known yet.
    public var identifiersLoaded: Bool

    public init(hasCover: Bool, hasDescription: Bool, tagCount: Int, hasSeries: Bool, identifierCount: Int, identifiersLoaded: Bool) {
        self.hasCover = hasCover
        self.hasDescription = hasDescription
        self.tagCount = tagCount
        self.hasSeries = hasSeries
        self.identifierCount = identifierCount
        self.identifiersLoaded = identifiersLoaded
    }
}
