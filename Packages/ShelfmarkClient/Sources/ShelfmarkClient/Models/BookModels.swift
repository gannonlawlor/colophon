#if SHELFMARK
import Foundation

/// A book from a metadata provider (`/api/metadata/search`, `/api/metadata/book`, the `book`
/// of `/api/releases`).
public struct ShelfmarkBook: Sendable, Equatable, Hashable, Identifiable, ShelfmarkJSONDecodable {
    /// How the server's own library check holds the book.
    public struct LibraryOwnership: Sendable, Equatable, Hashable {
        /// `owned`, `collection` (inside an omnibus) or nil.
        public var ebook: String?
        public var audiobook: String?
        public var ownsEbook: Bool { ebook != nil }
    }

    public struct DisplayField: Sendable, Equatable, Hashable {
        public var label: String
        public var value: String
        public var icon: String?
    }

    public var provider: String
    public var providerID: String
    public var providerDisplayName: String?
    public var title: String
    public var subtitle: String?
    public var authors: [String]
    public var isbn10: String?
    public var isbn13: String?
    /// Relative (`/api/covers/...`, needs auth) or absolute; nil when there is none.
    public var coverURL: String?
    public var description: String?
    public var publisher: String?
    public var publishYear: Int?
    public var language: String?
    public var genres: [String]
    public var sourceURL: String?
    public var displayFields: [DisplayField]
    public var seriesID: String?
    public var seriesName: String?
    public var seriesPosition: Double?
    public var seriesCount: Int?
    /// Present only when the server's library check is enabled.
    public var library: LibraryOwnership?

    public var id: String { "\(provider):\(providerID)" }
    public var authorLine: String { authors.joined(separator: ", ") }
    public var isbns: [String] { [isbn13, isbn10].compactMap { $0 } }

    public init(
        provider: String, providerID: String, title: String, authors: [String] = [], subtitle: String? = nil,
        isbn10: String? = nil, isbn13: String? = nil, coverURL: String? = nil, publishYear: Int? = nil,
        seriesName: String? = nil, seriesPosition: Double? = nil
    ) {
        self.provider = provider
        self.providerID = providerID
        self.title = title
        self.subtitle = subtitle
        self.authors = authors
        self.isbn10 = isbn10
        self.isbn13 = isbn13
        self.coverURL = coverURL
        self.publishYear = publishYear
        self.genres = []
        self.displayFields = []
        self.seriesName = seriesName
        self.seriesPosition = seriesPosition
    }

    init(json: ShelfmarkJSONObject) {
        provider = json.text("provider") ?? ""
        providerID = json.text("provider_id") ?? ""
        providerDisplayName = json.text("provider_display_name")
        title = json.text("title") ?? "Untitled"
        subtitle = json.text("subtitle")
        var authors = json.strings("authors").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if authors.isEmpty, let single = json.text("author") { authors = [single] }
        self.authors = authors
        isbn10 = json.text("isbn_10")
        isbn13 = json.text("isbn_13")
        coverURL = json.text("cover_url")
        description = json.text("description")
        publisher = json.text("publisher")
        publishYear = json.int("publish_year")
        language = json.text("language")
        genres = json.strings("genres")
        sourceURL = json.text("source_url")
        displayFields = json.array("display_fields").compactMap { value in
            let item = ShelfmarkJSONObject(value)
            guard let label = item.text("label"), let value = item.string("value") else { return nil }
            return DisplayField(label: label, value: value, icon: item.text("icon"))
        }
        seriesID = json.text("series_id")
        seriesName = json.text("series_name")
        seriesPosition = json.double("series_position")
        seriesCount = json.int("series_count")
        if json.has("library") {
            let library = json.object("library")
            self.library = LibraryOwnership(ebook: library.text("ebook"), audiobook: library.text("audiobook"))
        }
    }

    /// The `book_data` object `POST /api/requests` expects (built the way the web UI builds it).
    public func requestBookData(contentType: ShelfmarkContentType = .ebook) -> [String: ShelfmarkJSON] {
        var data: [String: ShelfmarkJSON] = [
            "title": .string(title),
            "author": .string(authorLine),
            "content_type": .string(contentType.rawValue),
            "provider": .string(provider),
            "provider_id": .string(providerID),
        ]
        if let publishYear { data["year"] = .string(String(publishYear)) }
        if let coverURL { data["preview"] = .string(coverURL) }
        if let seriesName { data["series_name"] = .string(seriesName) }
        if let seriesPosition { data["series_position"] = .number(seriesPosition) }
        if let seriesCount { data["series_count"] = .number(Double(seriesCount)) }
        if let subtitle { data["subtitle"] = .string(subtitle) }
        if let sourceURL { data["source_url"] = .string(sourceURL) }
        return data
    }
}

/// One page of `GET /api/metadata/search`.
public struct ShelfmarkSearchPage: Sendable, Equatable, ShelfmarkJSONDecodable {
    public var books: [ShelfmarkBook]
    public var provider: String?
    public var page: Int
    /// Often 0 even when there are results; page by `hasMore`.
    public var totalFound: Int
    public var hasMore: Bool

    public init(books: [ShelfmarkBook], page: Int = 1, hasMore: Bool = false) {
        self.books = books
        self.page = page
        self.hasMore = hasMore
        self.totalFound = books.count
    }

    init(json: ShelfmarkJSONObject) {
        books = json.array("books").compactMap { $0.object == nil ? nil : ShelfmarkBook(json: ShelfmarkJSONObject($0)) }
        provider = json.text("provider")
        page = json.int("page") ?? 1
        totalFound = json.int("total_found") ?? 0
        hasMore = json.bool("has_more") ?? false
    }
}

/// Parameters of a metadata search.
public struct ShelfmarkSearchQuery: Sendable, Equatable {
    public var text: String?
    /// Provider search fields, e.g. `["title": "…", "author": "…"]` (Open Library) or
    /// `["series": "…"]` (Hardcover's series capability).
    public var fields: [String: String]
    public var page: Int
    public var limit: Int
    public var sort: String?
    public var contentType: ShelfmarkContentType
    public var provider: String?

    public init(text: String? = nil, fields: [String: String] = [:], page: Int = 1, limit: Int = 30,
                sort: String? = nil, contentType: ShelfmarkContentType = .ebook, provider: String? = nil) {
        self.text = text
        self.fields = fields
        self.page = page
        self.limit = min(max(limit, 1), 100)
        self.sort = sort
        self.contentType = contentType
        self.provider = provider
    }

    var isEmpty: Bool {
        (text?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
            && fields.values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            items.append(URLQueryItem(name: "query", value: text))
        }
        for key in fields.keys.sorted() {
            let value = fields[key]!.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { items.append(URLQueryItem(name: key, value: value)) }
        }
        items.append(URLQueryItem(name: "page", value: String(page)))
        items.append(URLQueryItem(name: "limit", value: String(limit)))
        items.append(URLQueryItem(name: "content_type", value: contentType.rawValue))
        if let sort { items.append(URLQueryItem(name: "sort", value: sort)) }
        if let provider { items.append(URLQueryItem(name: "provider", value: provider)) }
        return items
    }
}
#endif
