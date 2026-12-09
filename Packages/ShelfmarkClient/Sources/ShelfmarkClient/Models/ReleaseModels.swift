#if SHELFMARK
import Foundation

/// A downloadable release from a release source (`GET /api/releases`).
public struct ShelfmarkRelease: Sendable, Equatable, Hashable, Identifiable, ShelfmarkJSONDecodable {
    public var source: String
    /// Opaque id within the source; also the queue task id once queued.
    public var sourceID: String
    public var title: String
    /// Lower-cased file format (`epub`, `pdf`, …) or nil when the source did not say.
    public var format: String?
    /// ISO 639-1 code when known.
    public var language: String?
    public var size: String?
    public var sizeBytes: Int64?
    public var infoURL: String?
    public var `protocol`: ShelfmarkReleaseProtocol?
    /// Display name of the indexer/site within the source.
    public var indexer: String?
    public var seeders: Int?
    public var peers: String?
    public var contentType: ShelfmarkContentType?
    /// Source-specific fields (`publish_date`, `grabs`, `freeleech`, …).
    public var extra: [String: ShelfmarkJSON]
    /// The release exactly as received; sent back verbatim when queueing so fields this client
    /// does not model still reach the server.
    public var raw: [String: ShelfmarkJSON]

    public var id: String { "\(source)|\(sourceID)" }

    public init(source: String, sourceID: String, title: String, format: String? = nil, language: String? = nil,
                size: String? = nil, sizeBytes: Int64? = nil, protocol: ShelfmarkReleaseProtocol? = nil, indexer: String? = nil,
                seeders: Int? = nil, contentType: ShelfmarkContentType? = .ebook) {
        self.source = source
        self.sourceID = sourceID
        self.title = title
        self.format = format?.lowercased()
        self.language = language
        self.size = size
        self.sizeBytes = sizeBytes
        self.protocol = `protocol`
        self.indexer = indexer
        self.seeders = seeders
        self.contentType = contentType
        self.extra = [:]
        var raw: [String: ShelfmarkJSON] = ["source": .string(source), "source_id": .string(sourceID), "title": .string(title)]
        if let format { raw["format"] = .string(format) }
        if let language { raw["language"] = .string(language) }
        if let size { raw["size"] = .string(size) }
        if let sizeBytes { raw["size_bytes"] = .number(Double(sizeBytes)) }
        if let `protocol` { raw["protocol"] = .string(`protocol`.rawValue) }
        if let contentType { raw["content_type"] = .string(contentType.rawValue) }
        self.raw = raw
    }

    init(json: ShelfmarkJSONObject) {
        raw = json.fields
        source = json.text("source") ?? ""
        sourceID = json.string("source_id") ?? ""
        title = json.text("title") ?? "Untitled release"
        format = json.text("format")?.lowercased()
        language = json.text("language")
        size = json.text("size")
        sizeBytes = json.double("size_bytes").map { Int64($0) }
        infoURL = json.text("info_url")
        `protocol` = json.text("protocol").map(ShelfmarkReleaseProtocol.init(rawValue:))
        indexer = json.text("indexer")
        seeders = json.int("seeders")
        peers = json.text("peers")
        contentType = json.text("content_type").map(ShelfmarkContentType.init(rawValue:))
        extra = json["extra"]?.object ?? [:]
    }
}

/// `GET /api/releases`.
public struct ShelfmarkReleaseResults: Sendable, Equatable, ShelfmarkJSONDecodable {
    public var book: ShelfmarkBook?
    public var releases: [ShelfmarkRelease]
    public var sourcesSearched: [String]
    /// Per-source failures ("Prowlarr: Connection refused"); results from other sources still count.
    public var errors: [String]
    /// Filters the first source supports (`format`, `language`, `indexer`).
    public var supportedFilters: [String]

    public init(book: ShelfmarkBook?, releases: [ShelfmarkRelease], sourcesSearched: [String] = [], errors: [String] = []) {
        self.book = book
        self.releases = releases
        self.sourcesSearched = sourcesSearched
        self.errors = errors
        self.supportedFilters = []
    }

    init(json: ShelfmarkJSONObject) {
        book = json.has("book") ? ShelfmarkBook(json: json.object("book")) : nil
        releases = json.array("releases").compactMap { $0.object == nil ? nil : ShelfmarkRelease(json: ShelfmarkJSONObject($0)) }
        sourcesSearched = json.strings("sources_searched")
        errors = json.strings("errors")
        supportedFilters = json.object("column_config").strings("supported_filters")
    }
}

/// Parameters of a release search for a metadata book.
public struct ShelfmarkReleaseQuery: Sendable, Equatable {
    public var book: ShelfmarkBook
    public var contentType: ShelfmarkContentType
    /// One source only; nil searches every enabled source.
    public var source: String?
    public var languages: [String]
    /// Ask sources to widen the search (title only, fewer filters).
    public var expandSearch: Bool

    public init(book: ShelfmarkBook, contentType: ShelfmarkContentType = .ebook, source: String? = nil,
                languages: [String] = [], expandSearch: Bool = false) {
        self.book = book
        self.contentType = contentType
        self.source = source
        self.languages = languages
        self.expandSearch = expandSearch
    }

    var queryItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "provider", value: book.provider),
            URLQueryItem(name: "book_id", value: book.providerID),
            URLQueryItem(name: "content_type", value: contentType.rawValue),
            URLQueryItem(name: "title", value: book.title),
        ]
        if !book.authors.isEmpty { items.append(URLQueryItem(name: "author", value: book.authorLine)) }
        if let source { items.append(URLQueryItem(name: "source", value: source)) }
        if !languages.isEmpty { items.append(URLQueryItem(name: "languages", value: languages.joined(separator: ","))) }
        if expandSearch { items.append(URLQueryItem(name: "expand_search", value: "true")) }
        return items
    }
}
#endif
