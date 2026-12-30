import Foundation

/// A book as an OPDS acquisition feed describes it: the bulk source of formats, file sizes and
/// publication dates (API_NOTES §4.3). OPDS feeds omit archived books.
public struct OPDSBookEntry: Sendable, Equatable {
    public var uuid: String
    /// Calibre book id, read from the acquisition or cover link.
    public var bookID: Int?
    public var title: String
    public var authors: [String]
    public var pubdate: Date?
    public var formats: [RemoteFormat]
    /// Tags (categories outside the `custom_column:` scheme).
    public var tags: [String]
    /// ISO 639-2 language codes.
    public var languageCodes: [String]

    /// Builds a book entry from a raw entry; `nil` when the entry is not a book
    /// (navigation entries have no `urn:uuid:` id).
    public init?(entry: OPDSEntry) {
        guard entry.id.hasPrefix("urn:uuid:") else { return nil }
        uuid = String(entry.id.dropFirst("urn:uuid:".count))
        title = entry.title
        authors = entry.authors
        pubdate = entry.published.flatMap(CWADateParser.parsePublicationDate)
        languageCodes = entry.languages
        tags = entry.categories
            .filter { !($0.scheme ?? "").hasPrefix("custom_column:") }
            .map { $0.label ?? $0.term }

        var formats: [RemoteFormat] = []
        var bookID: Int?
        for link in entry.links {
            if link.rel == "http://opds-spec.org/acquisition",
               let parsed = Self.downloadPath(link.href) {
                bookID = bookID ?? parsed.id
                formats.append(RemoteFormat(
                    format: parsed.format, size: link.length,
                    modified: link.mtime.flatMap(CWADateParser.parse)
                ))
            } else if bookID == nil, let rel = link.rel, rel.hasPrefix("http://opds-spec.org/image") {
                bookID = Self.coverID(link.href)
            }
        }
        self.formats = formats
        self.bookID = bookID
    }

    /// `/opds/download/<id>/<format>/` (possibly below a path prefix).
    static func downloadPath(_ href: String) -> (id: Int, format: String)? {
        let parts = href.split(separator: "/").map(String.init)
        guard let index = parts.lastIndex(of: "download"), index + 2 < parts.count,
              let id = Int(parts[index + 1])
        else { return nil }
        return (id, parts[index + 2].uppercased())
    }

    /// `/opds/cover/<id>` (possibly below a path prefix).
    static func coverID(_ href: String) -> Int? {
        let parts = href.split(separator: "/").map(String.init)
        guard let index = parts.lastIndex(where: { $0.hasPrefix("cover") }), index + 1 < parts.count else { return nil }
        return Int(parts[index + 1])
    }
}

/// One page of an OPDS book feed.
public struct OPDSBookPage: Sendable, Equatable {
    public var books: [OPDSBookEntry]
    /// Number of `<entry>` elements on the page (used to advance the offset).
    public var entryCount: Int
    public var hasNextLink: Bool

    public init(books: [OPDSBookEntry], entryCount: Int, hasNextLink: Bool) {
        self.books = books
        self.entryCount = entryCount
        self.hasNextLink = hasNextLink
    }
}

/// A shelf from `/opds/shelfindex` or `/opds/magicshelfindex`.
public struct RemoteShelf: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable, Codable {
        case regular
        case magic
    }

    public var id: Int
    public var kind: Kind
    /// Name without the " (Public)" / " (Magic)" suffix the feed adds.
    public var name: String
    /// Only known for regular shelves (from the " (Public)" suffix).
    public var isPublic: Bool
    /// The emoji CWA puts in front of a magic shelf's name ("📖"), if any.
    public var icon: String?

    public init(id: Int, kind: Kind, name: String, isPublic: Bool, icon: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.isPublic = isPublic
        self.icon = icon
    }

    /// Builds a shelf from a navigation entry (`<id>/opds/shelf/3</id>`).
    init?(entry: OPDSEntry, kind: Kind) {
        let marker = kind == .regular ? "shelf" : "magicshelf"
        let candidates = [entry.id] + entry.links.map(\.href)
        var found: Int?
        for candidate in candidates {
            let parts = candidate.split(separator: "/").map(String.init)
            if let index = parts.lastIndex(of: marker), index + 1 < parts.count,
               let id = Int(parts[index + 1].split(separator: "?").first ?? "") {
                found = id
                break
            }
        }
        guard let found else { return nil }
        var name = entry.title
        var isPublic = false
        if kind == .regular, name.hasSuffix(" (Public)") {
            name = String(name.dropLast(" (Public)".count))
            isPublic = true
        }
        var icon: String?
        if kind == .magic {
            // CWA says "(Magic)", NextGen "(Smart shelves)".
            for suffix in [" (Magic)", " (Smart shelves)"] where name.hasSuffix(suffix) {
                name = String(name.dropLast(suffix.count))
            }
            // "📖 Currently Reading": a leading non-alphanumeric token is the shelf's icon.
            if let space = name.firstIndex(of: " "),
               let first = name.unicodeScalars.first,
               !CharacterSet.alphanumerics.contains(first), !CharacterSet.punctuationCharacters.contains(first) {
                icon = String(name[..<space])
                name = String(name[name.index(after: space)...])
            }
        }
        self.init(id: found, kind: kind, name: name, isPublic: isPublic, icon: icon)
    }
}
