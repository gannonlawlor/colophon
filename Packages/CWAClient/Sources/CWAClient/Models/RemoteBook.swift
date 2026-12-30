import Foundation

/// One row of `/ajax/listbooks`, cleaned up. Fields the route always leaves empty
/// (pubdate, rating, identifiers, formats, last-modified) are not here; see `RemoteBookDetails`
/// and `OPDSBookEntry` for those.
public struct RemoteBook: Sendable, Equatable, Hashable {
    /// Calibre book id.
    public var id: Int
    public var uuid: String
    public var title: String
    public var titleSort: String
    /// Author names in order (the route joins them with `" & "`).
    public var authors: [String]
    public var authorSort: String
    /// Series name, `nil` when the book has none.
    public var series: String?
    /// Position in the series, `nil` when the book has no series (the route reports 1.0 then).
    public var seriesIndex: Double?
    /// Tags. The route joins them with `","`; see `ListSplitting.splitCalibreList` for how
    /// tags containing a comma are recovered.
    public var tags: [String]
    public var publishers: [String]
    /// Language display names in the server's locale ("English").
    public var languages: [String]
    /// Description as sanitised HTML, `nil` when empty.
    public var comments: String?
    public var hasCover: Bool
    /// Calibre's `books.isbn` column (rarely set; not the `isbn` identifier).
    public var isbn: String?
    /// Date added to the library.
    public var dateAdded: Date
    /// Folder relative to the library root.
    public var path: String
    /// Per requesting user.
    public var isArchived: Bool
    /// Per requesting user.
    public var isRead: Bool
    /// Number of files the book has (from the `data` field; formats themselves are not listed).
    public var fileCount: Int
    /// Custom column values that are set (empty ones omitted).
    public var customColumns: [CustomColumnValue]

    public init(
        id: Int, uuid: String, title: String, titleSort: String, authors: [String], authorSort: String,
        series: String?, seriesIndex: Double?, tags: [String], publishers: [String], languages: [String],
        comments: String?, hasCover: Bool, isbn: String?, dateAdded: Date, path: String,
        isArchived: Bool, isRead: Bool, fileCount: Int, customColumns: [CustomColumnValue]
    ) {
        self.id = id
        self.uuid = uuid
        self.title = title
        self.titleSort = titleSort
        self.authors = authors
        self.authorSort = authorSort
        self.series = series
        self.seriesIndex = seriesIndex
        self.tags = tags
        self.publishers = publishers
        self.languages = languages
        self.comments = comments
        self.hasCover = hasCover
        self.isbn = isbn
        self.dateAdded = dateAdded
        self.path = path
        self.isArchived = isArchived
        self.isRead = isRead
        self.fileCount = fileCount
        self.customColumns = customColumns
    }
}

/// A custom column value from listbooks.
public struct CustomColumnValue: Sendable, Equatable, Hashable {
    /// Route key, e.g. `custom_column_1`.
    public var key: String
    /// Display label when the server supplied one ("Mood").
    public var label: String?
    /// Value as the server serialised it (multi-value columns joined with `","`).
    public var value: String

    public init(key: String, label: String?, value: String) {
        self.key = key
        self.label = label
        self.value = value
    }
}

/// One page of `/ajax/listbooks`.
public struct BookListPage: Sendable, Equatable {
    /// Number of books matching the search (all books when there is no search).
    public var total: Int
    /// Number of books in the library.
    public var totalNotFiltered: Int
    public var books: [RemoteBook]
    /// Calibre-Web-NextGen's listing carries the last modification in the field CWA fills with
    /// the date added, so `dateAdded` of these books is not yet right (`CWAClient+DateAdded`).
    var dateAddedIsLastModified = false

    public init(total: Int, totalNotFiltered: Int, books: [RemoteBook]) {
        self.total = total
        self.totalNotFiltered = totalNotFiltered
        self.books = books
    }
}

/// A file format of a book with its recorded size. Sizes are approximate: CWA rewrites files
/// after metadata edits without updating the recorded size (API_NOTES §4.3).
public struct RemoteFormat: Sendable, Equatable, Hashable {
    /// Upper-case format name ("EPUB").
    public var format: String
    public var size: Int64?
    public var modified: Date?

    public init(format: String, size: Int64?, modified: Date?) {
        self.format = format.uppercased()
        self.size = size
        self.modified = modified
    }
}

/// `/ajax/book/<uuid>` (HTTP Basic): the per-book fields listbooks lacks.
public struct RemoteBookDetails: Sendable, Equatable {
    public var id: Int
    public var uuid: String
    /// Publication date, `nil` when calibre's "undefined" date (year 101) is stored.
    public var pubdate: Date?
    /// Rating on calibre's 0–10 scale (2 per star; odd values are half stars), `nil` when unrated.
    public var rating: Int?
    public var lastModified: Date?
    public var formats: [RemoteFormat]
    /// ISO 639-2 codes ("eng").
    public var languageCodes: [String]
    /// Exact tag list (not comma-joined, so tags containing commas survive).
    public var tags: [String]
    public var authors: [String]
    public var dateAdded: Date?

    public init(
        id: Int, uuid: String, pubdate: Date?, rating: Int?, lastModified: Date?,
        formats: [RemoteFormat], languageCodes: [String], tags: [String], authors: [String], dateAdded: Date? = nil
    ) {
        self.dateAdded = dateAdded
        self.id = id
        self.uuid = uuid
        self.pubdate = pubdate
        self.rating = rating
        self.lastModified = lastModified
        self.formats = formats
        self.languageCodes = languageCodes
        self.tags = tags
        self.authors = authors
    }
}
