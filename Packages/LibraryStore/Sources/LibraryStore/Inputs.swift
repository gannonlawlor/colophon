import Foundation

/// A book as the listing (`/ajax/listbooks`) describes it, ready to upsert.
/// `LibraryStore` does not depend on `CWAClient`; `LibrarySync` maps client models to these.
public struct BookInput: Sendable, Equatable {
    /// How a stand-in uuid starts. CWA 5's lists have no uuids, so the client makes one up there
    /// (`RemoteBook.placeholderUUID`); the store keeps the real one once a feed told it.
    public static let placeholderUUIDPrefix = "colophon-book-"

    public var id: Int
    public var uuid: String
    public var title: String
    public var titleSort: String
    public var authors: [String]
    public var authorSort: String
    public var series: String?
    public var seriesIndex: Double?
    public var tags: [String]
    public var publishers: [String]
    public var languages: [String]
    public var comments: String?
    public var hasCover: Bool
    public var isbn: String?
    public var dateAdded: Date
    public var path: String
    public var isArchived: Bool
    public var isRead: Bool
    public var fileCount: Int
    public var customColumns: [CustomColumnInput]

    public init(
        id: Int, uuid: String, title: String, titleSort: String, authors: [String], authorSort: String,
        series: String? = nil, seriesIndex: Double? = nil, tags: [String] = [], publishers: [String] = [],
        languages: [String] = [], comments: String? = nil, hasCover: Bool = true, isbn: String? = nil,
        dateAdded: Date, path: String = "", isArchived: Bool = false, isRead: Bool = false,
        fileCount: Int = 1, customColumns: [CustomColumnInput] = []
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

    /// A stable fingerprint of every listing field. When it changes, the book's enrichment is
    /// considered stale (the listing has no last-modified time to compare instead).
    public var listingHash: String {
        var parts: [String] = [
            String(id), uuid, title, titleSort, authors.joined(separator: "\u{1E}"), authorSort,
            series ?? "", seriesIndex.map { String($0) } ?? "", tags.joined(separator: "\u{1E}"),
            publishers.joined(separator: "\u{1E}"), languages.joined(separator: "\u{1E}"), comments ?? "",
            hasCover ? "1" : "0", isbn ?? "", String(dateAdded.timeIntervalSince1970), path,
            isArchived ? "1" : "0", isRead ? "1" : "0", String(fileCount),
        ]
        parts += customColumns.map { "\($0.key)=\($0.value)" }
        return StableHash.fnv1a(parts.joined(separator: "\u{1F}"))
    }
}

/// A custom column value (generic key/value).
public struct CustomColumnInput: Sendable, Equatable {
    /// Route key, e.g. `custom_column_1`.
    public var key: String
    public var label: String?
    public var value: String

    public init(key: String, label: String?, value: String) {
        self.key = key
        self.label = label
        self.value = value
    }
}

/// A file format with its (approximate) size.
public struct FormatInput: Sendable, Equatable {
    public var format: String
    public var size: Int64?
    public var modified: Date?

    public init(format: String, size: Int64?, modified: Date?) {
        self.format = format.uppercased()
        self.size = size
        self.modified = modified
    }
}

/// Fields that only enrichment sources provide.
public struct EnrichmentInput: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// OPDS feed page: formats, sizes, publication date, exact tags.
        case opds
        /// `/ajax/book/<uuid>`: also rating, last-modified and the exact tag list.
        case details
    }

    public var bookID: Int
    public var source: Source
    public var pubdate: Date?
    /// 0–10 (calibre scale); only from `.details`.
    public var rating: Int?
    /// Only from `.details`.
    public var lastModified: Date?
    public var formats: [FormatInput]
    /// The book's real uuid (OPDS feed), stored for a book listed under a stand-in.
    public var uuid: String?
    /// Exact tag list (`.details`, and `.opds` whose categories carry each tag whole); replaces
    /// the listing's comma-split tags.
    public var exactTags: [String]?

    public init(
        bookID: Int, source: Source, pubdate: Date?, rating: Int? = nil, lastModified: Date? = nil,
        formats: [FormatInput], exactTags: [String]? = nil, uuid: String? = nil
    ) {
        self.bookID = bookID
        self.source = source
        self.pubdate = pubdate
        self.rating = rating
        self.lastModified = lastModified
        self.formats = formats
        self.exactTags = exactTags
        self.uuid = uuid
    }
}

/// Kind of shelf.
public enum ShelfKind: String, Sendable, Codable, CaseIterable {
    case regular
    /// CWA magic shelves: rule-based, read-only in the app.
    case magic
}

/// A shelf to store, with its membership when known.
public struct ShelfInput: Sendable, Equatable {
    public var serverID: Int
    public var kind: ShelfKind
    public var name: String
    public var isPublic: Bool
    public var icon: String?
    /// Book ids on the shelf in server order; `nil` keeps whatever membership is stored.
    public var bookIDs: [Int]?

    public init(serverID: Int, kind: ShelfKind, name: String, isPublic: Bool, icon: String? = nil, bookIDs: [Int]?) {
        self.serverID = serverID
        self.kind = kind
        self.name = name
        self.isPublic = isPublic
        self.icon = icon
        self.bookIDs = bookIDs
    }
}

/// A book id with its uuid (what the enrichment pass needs to call `/ajax/book/<uuid>`).
public struct BookReference: Sendable, Hashable {
    public var id: Int
    public var uuid: String

    public init(id: Int, uuid: String) {
        self.id = id
        self.uuid = uuid
    }
}

/// Counts from an upsert.
public struct UpsertResult: Sendable, Equatable {
    public var inserted = 0
    public var updated = 0
    public var unchanged = 0

    public init(inserted: Int = 0, updated: Int = 0, unchanged: Int = 0) {
        self.inserted = inserted
        self.updated = updated
        self.unchanged = unchanged
    }
}

enum StableHash {
    /// 64-bit FNV-1a, hex. Stable across launches (unlike `Hasher`).
    static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash, radix: 16)
    }
}
