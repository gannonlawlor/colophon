import Foundation
import GRDB

extension LibraryStore {
    // MARK: - Book lists

    /// A page of books matching `query`, in its sort order.
    public func books(matching query: BookQuery, limit: Int = 100, offset: Int = 0) throws -> [BookListItem] {
        try writer.read { db in try Self.books(db, query: query, limit: limit, offset: offset) }
    }

    /// Number of books matching `query`.
    public func bookCount(matching query: BookQuery) throws -> Int {
        try writer.read { db in try Self.bookCount(db, query: query) }
    }

    /// Number of stored books, archived included.
    public func totalBookCount() throws -> Int {
        try writer.read(Self.totalBookCount)
    }

    /// Full-text search ranked by relevance (bm25: title weighs most, description least).
    /// Archived books are included. Empty or token-less text returns no results.
    public func search(_ text: String, limit: Int = 50) throws -> [BookListItem] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else { return [] }
        return try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT \(BookListItem.columns) FROM bookSearch
                JOIN book ON book.id = bookSearch.rowid
                LEFT JOIN series ON series.id = book.seriesId
                WHERE bookSearch MATCH ?
                ORDER BY bm25(bookSearch, 10.0, 5.0, 3.0, 2.0, 1.0), book.dateAdded DESC
                LIMIT ?
                """, arguments: [pattern, limit]).map(BookListItem.init(row:))
        }
    }

    /// The most recently added books grouped by calendar day, newest first.
    public func recentlyAdded(limit: Int = 200, calendar: Calendar = .current) throws -> [RecentlyAddedSection] {
        try writer.read { db in try Self.recentlyAdded(db, limit: limit, calendar: calendar) }
    }

    // MARK: - Detail

    /// Everything stored about one book, or `nil` when it is not stored.
    public func bookDetail(id: Int) throws -> BookDetail? {
        try writer.read { db in try Self.bookDetail(db, id: id) }
    }

    // MARK: - Facets and shelves

    /// Distinct values of a facet with book counts, for filter pickers, sorted by name.
    /// Counts include archived books.
    public func facetValues(_ kind: FacetKind) throws -> [FacetValue] {
        try writer.read { db in try Self.facetValues(db, kind: kind) }
    }

    /// Stored shelves in server order (regular shelves, then magic shelves).
    public func shelves() throws -> [ShelfSummary] {
        try writer.read(Self.shelves)
    }

    // MARK: - Implementations (shared with observation)

    static func books(_ db: Database, query: BookQuery, limit: Int, offset: Int) throws -> [BookListItem] {
        guard let condition = query.whereClause() else { return [] }
        let sql: SQL = """
            SELECT \(sql: BookListItem.columns) FROM book
            LEFT JOIN series ON series.id = book.seriesId
            WHERE \(condition)
            ORDER BY \(sql: query.orderClause())
            LIMIT \(limit) OFFSET \(offset)
            """
        return try SQLRequest<Row>(literal: sql).fetchAll(db).map(BookListItem.init(row:))
    }

    static func bookCount(_ db: Database, query: BookQuery) throws -> Int {
        guard let condition = query.whereClause() else { return 0 }
        let sql: SQL = "SELECT COUNT(*) FROM book WHERE \(condition)"
        return try SQLRequest<Int>(literal: sql).fetchOne(db) ?? 0
    }

    static func totalBookCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM book") ?? 0
    }

    static func recentlyAdded(_ db: Database, limit: Int, calendar: Calendar) throws -> [RecentlyAddedSection] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT \(BookListItem.columns),
                   book.comments,
                   (SELECT COUNT(*) FROM bookTag WHERE bookTag.bookId = book.id) AS tagCount,
                   (SELECT COUNT(*) FROM bookIdentifier WHERE bookIdentifier.bookId = book.id) AS identifierCount,
                   e.identifiersAt
            FROM book LEFT JOIN series ON series.id = book.seriesId
            LEFT JOIN bookEnrichment e ON e.bookId = book.id
            ORDER BY book.dateAdded DESC, book.id DESC LIMIT ?
            """, arguments: [limit])
        var sections: [RecentlyAddedSection] = []
        for row in rows {
            let item = BookListItem(row: row)
            let comments: String? = row["comments"]
            let identifiersAt: Date? = row["identifiersAt"]
            let facts = MetadataFacts(
                hasCover: item.hasCover,
                hasDescription: comments.map { !HTMLText.plainText($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false,
                tagCount: row["tagCount"],
                hasSeries: item.seriesName != nil,
                identifierCount: row["identifierCount"],
                identifiersLoaded: identifiersAt != nil
            )
            let entry = RecentlyAddedEntry(item: item, facts: facts)
            let day = calendar.startOfDay(for: item.dateAdded)
            if sections.last?.day == day {
                sections[sections.count - 1].entries.append(entry)
            } else {
                sections.append(RecentlyAddedSection(day: day, entries: [entry]))
            }
        }
        return sections
    }

    static func bookDetail(_ db: Database, id: Int) throws -> BookDetail? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT \(BookListItem.columns), book.comments, book.isbn, book.path, book.fileCount, book.lastModified,
                   book.seriesId, e.opdsAt, e.detailsAt, e.identifiersAt
            FROM book LEFT JOIN series ON series.id = book.seriesId
            LEFT JOIN bookEnrichment e ON e.bookId = book.id
            WHERE book.id = ?
            """, arguments: [id]) else { return nil }

        func linked(_ table: String) throws -> [NamedValue] {
            let link = "book" + table.prefix(1).uppercased() + table.dropFirst()
            return try Row.fetchAll(db, sql: """
                SELECT \(table).id, \(table).name FROM \(link) JOIN \(table) ON \(table).id = \(link).\(table)Id
                WHERE \(link).bookId = ? ORDER BY \(link).position
                """, arguments: [id]).map { NamedValue(id: $0["id"], name: $0["name"]) }
        }

        let item = BookListItem(row: row)
        let seriesID: Int64? = row["seriesId"]
        let shelfRows = try Row.fetchAll(db, sql: """
            SELECT shelf.*, (SELECT COUNT(*) FROM shelfBook sb WHERE sb.shelfId = shelf.id) AS bookCount
            FROM shelfBook JOIN shelf ON shelf.id = shelfBook.shelfId
            WHERE shelfBook.bookId = ? ORDER BY shelf.position
            """, arguments: [id])
        return BookDetail(
            item: item,
            comments: row["comments"],
            isbn: row["isbn"],
            path: row["path"],
            fileCount: row["fileCount"],
            lastModified: row["lastModified"],
            authors: try linked("author"),
            series: seriesID.flatMap { id in item.seriesName.map { NamedValue(id: id, name: $0) } },
            tags: try linked("tag"),
            publishers: try linked("publisher"),
            languages: try linked("language"),
            formats: try Row.fetchAll(db, sql: "SELECT format, size, modified FROM bookFormat WHERE bookId = ? ORDER BY format", arguments: [id])
                .map { BookFormatInfo(format: $0["format"], size: $0["size"], modified: $0["modified"]) },
            identifiers: try Row.fetchAll(db, sql: "SELECT type, value FROM bookIdentifier WHERE bookId = ? ORDER BY type", arguments: [id])
                .map { IdentifierInfo(type: $0["type"], value: $0["value"]) },
            shelves: shelfRows.compactMap(shelfSummary),
            customColumns: try Row.fetchAll(db, sql: "SELECT key, label, value FROM bookCustomColumn WHERE bookId = ? ORDER BY \(CustomColumnSQL.keyOrder)", arguments: [id])
                .map { CustomColumnInfo(key: $0["key"], label: $0["label"], value: $0["value"]) },
            enrichment: EnrichmentStatus(opdsAt: row["opdsAt"], detailsAt: row["detailsAt"], identifiersAt: row["identifiersAt"])
        )
    }

    static func facetValues(_ db: Database, kind: FacetKind) throws -> [FacetValue] {
        let order = "ORDER BY name COLLATE swiftLocalizedStandardCompare"
        switch kind {
        case .format:
            return try Row.fetchAll(db, sql: "SELECT format AS name, COUNT(*) AS n FROM bookFormat GROUP BY format \(order)")
                .map { FacetValue(valueID: nil, name: $0["name"], bookCount: $0["n"]) }
        case .series:
            return try Row.fetchAll(db, sql: """
                SELECT series.id, series.name, COUNT(book.id) AS n FROM series JOIN book ON book.seriesId = series.id
                GROUP BY series.id \(order)
                """).map { FacetValue(valueID: $0["id"], name: $0["name"], bookCount: $0["n"]) }
        case .author, .tag, .language, .publisher:
            let table = kind.rawValue
            let link = "book" + table.prefix(1).uppercased() + table.dropFirst()
            return try Row.fetchAll(db, sql: """
                SELECT \(table).id, \(table).name, COUNT(\(link).bookId) AS n FROM \(table)
                JOIN \(link) ON \(link).\(table)Id = \(table).id
                GROUP BY \(table).id \(order)
                """).map { FacetValue(valueID: $0["id"], name: $0["name"], bookCount: $0["n"]) }
        }
    }

    static func shelves(_ db: Database) throws -> [ShelfSummary] {
        try Row.fetchAll(db, sql: """
            SELECT shelf.*, (SELECT COUNT(*) FROM shelfBook WHERE shelfBook.shelfId = shelf.id) AS bookCount
            FROM shelf ORDER BY kind = 'magic', position
            """).compactMap(shelfSummary)
    }

    static func shelfSummary(_ row: Row) -> ShelfSummary? {
        guard let kind = ShelfKind(rawValue: row["kind"]) else { return nil }
        return ShelfSummary(id: row["id"], serverID: row["serverId"], kind: kind, name: row["name"],
                            isPublic: row["isPublic"], icon: row["icon"], bookCount: row["bookCount"])
    }
}
