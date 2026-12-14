import Foundation
import GRDB

/// Browseable shortcuts for the idle Search screen: popular tags, top series, and top authors
/// across non-archived books.
public struct SearchBrowseOverview: Sendable, Hashable {
    public var totalBooks: Int
    public var popularTags: [FacetValue]
    public var topSeries: [FacetValue]
    public var topAuthors: [FacetValue]

    public init(
        totalBooks: Int = 0,
        popularTags: [FacetValue] = [],
        topSeries: [FacetValue] = [],
        topAuthors: [FacetValue] = []
    ) {
        self.totalBooks = totalBooks
        self.popularTags = popularTags
        self.topSeries = topSeries
        self.topAuthors = topAuthors
    }

    public static let empty = SearchBrowseOverview()
}

/// Live auto-suggest matches for authors, series, and tags as the user types in Search.
public struct SearchSuggestions: Sendable, Hashable {
    public var authors: [FacetValue]
    public var series: [FacetValue]
    public var tags: [FacetValue]

    public init(authors: [FacetValue] = [], series: [FacetValue] = [], tags: [FacetValue] = []) {
        self.authors = authors
        self.series = series
        self.tags = tags
    }

    public var isEmpty: Bool {
        authors.isEmpty && series.isEmpty && tags.isEmpty
    }

    public static let empty = SearchSuggestions()
}

extension LibraryStore {
    /// Popular tags, series, and authors for the idle Search screen, in one read transaction.
    public func searchBrowseOverview(
        tagLimit: Int = 12,
        seriesLimit: Int = 6,
        authorLimit: Int = 8
    ) throws -> SearchBrowseOverview {
        try writer.read { db in
            try Self.searchBrowseOverview(db, tagLimit: tagLimit, seriesLimit: seriesLimit, authorLimit: authorLimit)
        }
    }

    /// `searchBrowseOverview`, refreshed automatically whenever the library changes.
    public func observeSearchBrowseOverview(
        tagLimit: Int = 12,
        seriesLimit: Int = 6,
        authorLimit: Int = 8
    ) -> AsyncThrowingStream<SearchBrowseOverview, any Error> {
        observe { db in
            try Self.searchBrowseOverview(db, tagLimit: tagLimit, seriesLimit: seriesLimit, authorLimit: authorLimit)
        }
    }

    /// Matching authors, series, and tags for `query` (prefix/word-start matches ranked first,
    /// then substring matches, ordered by non-archived book count).
    public func searchSuggestions(
        matching query: String,
        authorLimit: Int = 4,
        seriesLimit: Int = 4,
        tagLimit: Int = 5
    ) throws -> SearchSuggestions {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        return try writer.read { db in
            let authors = try Self.nonArchivedFacetValues(db, kind: .author)
            let series = try Self.nonArchivedFacetValues(db, kind: .series)
            let tags = try Self.nonArchivedFacetValues(db, kind: .tag)
            return SearchSuggestions(
                authors: Self.rankSuggestions(authors, matching: trimmed, limit: authorLimit),
                series: Self.rankSuggestions(series, matching: trimmed, limit: seriesLimit),
                tags: Self.rankSuggestions(tags, matching: trimmed, limit: tagLimit)
            )
        }
    }

    private static func searchBrowseOverview(
        _ db: Database,
        tagLimit: Int,
        seriesLimit: Int,
        authorLimit: Int
    ) throws -> SearchBrowseOverview {
        let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM book") ?? 0
        guard total > 0 else { return .empty }

        let popularTags = try Row.fetchAll(db, sql: """
            SELECT tag.id, tag.name, COUNT(bookTag.bookId) AS n
            FROM tag
            JOIN bookTag ON bookTag.tagId = tag.id
            JOIN book ON book.id = bookTag.bookId
            WHERE book.isArchived = 0
            GROUP BY tag.id
            ORDER BY n DESC, tag.name COLLATE swiftLocalizedStandardCompare
            LIMIT ?
            """, arguments: [tagLimit])
            .map { FacetValue(valueID: $0["id"], name: $0["name"], bookCount: $0["n"]) }

        let topSeries = try Row.fetchAll(db, sql: """
            SELECT series.id, series.name, COUNT(book.id) AS n
            FROM series
            JOIN book ON book.seriesId = series.id
            WHERE book.isArchived = 0
            GROUP BY series.id
            ORDER BY n DESC, series.name COLLATE swiftLocalizedStandardCompare
            LIMIT ?
            """, arguments: [seriesLimit])
            .map { FacetValue(valueID: $0["id"], name: $0["name"], bookCount: $0["n"]) }

        let topAuthors = try Row.fetchAll(db, sql: """
            SELECT author.id, author.name, COUNT(bookAuthor.bookId) AS n
            FROM author
            JOIN bookAuthor ON bookAuthor.authorId = author.id
            JOIN book ON book.id = bookAuthor.bookId
            WHERE book.isArchived = 0
            GROUP BY author.id
            ORDER BY n DESC, author.name COLLATE swiftLocalizedStandardCompare
            LIMIT ?
            """, arguments: [authorLimit])
            .map { FacetValue(valueID: $0["id"], name: $0["name"], bookCount: $0["n"]) }

        return SearchBrowseOverview(
            totalBooks: total,
            popularTags: popularTags,
            topSeries: topSeries,
            topAuthors: topAuthors
        )
    }

    private static func nonArchivedFacetValues(_ db: Database, kind: FacetKind) throws -> [FacetValue] {
        switch kind {
        case .series:
            return try Row.fetchAll(db, sql: """
                SELECT series.id, series.name, COUNT(book.id) AS n
                FROM series
                JOIN book ON book.seriesId = series.id
                WHERE book.isArchived = 0
                GROUP BY series.id
                """).map { FacetValue(valueID: $0["id"], name: $0["name"], bookCount: $0["n"]) }
        case .author, .tag:
            let table = kind.rawValue
            let link = "book" + table.prefix(1).uppercased() + table.dropFirst()
            return try Row.fetchAll(db, sql: """
                SELECT \(table).id, \(table).name, COUNT(\(link).bookId) AS n
                FROM \(table)
                JOIN \(link) ON \(link).\(table)Id = \(table).id
                JOIN book ON book.id = \(link).bookId
                WHERE book.isArchived = 0
                GROUP BY \(table).id
                """).map { FacetValue(valueID: $0["id"], name: $0["name"], bookCount: $0["n"]) }
        case .format, .language, .publisher:
            return try facetValues(db, kind: kind)
        }
    }

    /// Ranks matching facet values: exact/prefix match on the full name (tier 0), word-boundary
    /// prefix match such as "Austen" in "Jane Austen" (tier 1), then any substring match (tier 2),
    /// breaking ties by book count descending then localized name.
    static func rankSuggestions(_ values: [FacetValue], matching query: String, limit: Int) -> [FacetValue] {
        guard limit > 0 else { return [] }
        let foldedQuery = fold(query)
        guard !foldedQuery.isEmpty else { return [] }

        var scored: [(tier: Int, value: FacetValue)] = []
        scored.reserveCapacity(min(values.count, limit * 4))
        for value in values {
            let foldedName = fold(value.name)
            guard let range = foldedName.range(of: foldedQuery) else { continue }
            let tier: Int
            if range.lowerBound == foldedName.startIndex {
                tier = 0
            } else {
                let prev = foldedName[foldedName.index(before: range.lowerBound)]
                tier = (!prev.isLetter && !prev.isNumber) ? 1 : 2
            }
            scored.append((tier, value))
        }
        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.value.bookCount != rhs.value.bookCount { return lhs.value.bookCount > rhs.value.bookCount }
            return lhs.value.name.localizedStandardCompare(rhs.value.name) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.value))
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
