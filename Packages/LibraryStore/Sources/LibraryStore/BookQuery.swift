import Foundation
import GRDB

/// Sort orders for book lists.
public enum BookSort: String, Sendable, CaseIterable, Codable {
    /// Date added (default descending: newest first).
    case dateAdded
    /// Title sort (calibre's `sort`, "Hound of the Baskervilles, The").
    case title
    /// Author sort, then title.
    case author
    /// Series name then index; books without a series come last in both directions.
    case series
}

/// Read-state filter.
public enum ReadFilter: String, Sendable, Codable {
    case read, unread
}

/// Archive filter. CWA's web UI hides archived books from library views, so `.hide` is the default.
public enum ArchivedFilter: String, Sendable, Codable {
    case hide, include, only
}

/// Combinable filters. Different categories combine with AND. Within a category, authors,
/// series, languages, publishers and formats match any of the chosen values; tags must all match.
public struct BookFilter: Sendable, Hashable, Codable {
    public var authorIDs: Set<Int64> = []
    public var seriesIDs: Set<Int64> = []
    public var tagIDs: Set<Int64> = []
    public var languageIDs: Set<Int64> = []
    public var publisherIDs: Set<Int64> = []
    /// Upper-case format names ("EPUB").
    public var formats: Set<String> = []
    /// Local shelf id.
    public var shelfID: Int64?
    /// Only these books (e.g. a magic shelf's contents fetched from the server); `nil` for no limit.
    public var bookIDs: Set<Int>?
    public var read: ReadFilter?
    public var archived: ArchivedFilter = .hide
    /// Only books that need attention under a rule (see `AttentionRule`).
    public var attention: AttentionScope?
    /// Custom column values by column key (`custom_column_1`). A book matches a column when its
    /// value is any of the chosen values, or (multi-value columns) has any of them as an item.
    public var customColumns: [String: Set<String>] = [:]

    public init() {}

    /// True when no filter is active (archived at its default).
    public var isEmpty: Bool { self == BookFilter() }
}

/// What a book list shows: filters, optional full-text search and the sort.
public struct BookQuery: Sendable, Hashable, Codable {
    public var sort: BookSort = .dateAdded
    public var ascending: Bool = false
    public var filter = BookFilter()
    /// Full-text search over title, authors, series, tags and description (prefix match per word).
    public var searchText: String = ""

    public init(sort: BookSort = .dateAdded, ascending: Bool = false, filter: BookFilter = BookFilter(), searchText: String = "") {
        self.sort = sort
        self.ascending = ascending
        self.filter = filter
        self.searchText = searchText
    }

    /// The WHERE clause (without the keyword); `nil` when the search text has no searchable token.
    func whereClause() -> SQL? {
        var clauses: [SQL] = []
        let f = filter
        if !f.authorIDs.isEmpty {
            clauses.append("book.id IN (SELECT bookId FROM bookAuthor WHERE authorId IN \(Array(f.authorIDs)))")
        }
        if !f.seriesIDs.isEmpty {
            clauses.append("book.seriesId IN \(Array(f.seriesIDs))")
        }
        if !f.tagIDs.isEmpty {
            clauses.append("""
                book.id IN (SELECT bookId FROM bookTag WHERE tagId IN \(Array(f.tagIDs))
                            GROUP BY bookId HAVING COUNT(*) = \(f.tagIDs.count))
                """)
        }
        if !f.languageIDs.isEmpty {
            clauses.append("book.id IN (SELECT bookId FROM bookLanguage WHERE languageId IN \(Array(f.languageIDs)))")
        }
        if !f.publisherIDs.isEmpty {
            clauses.append("book.id IN (SELECT bookId FROM bookPublisher WHERE publisherId IN \(Array(f.publisherIDs)))")
        }
        if !f.formats.isEmpty {
            clauses.append("book.id IN (SELECT bookId FROM bookFormat WHERE format IN \(f.formats.map { $0.uppercased() }))")
        }
        if let bookIDs = f.bookIDs {
            clauses.append(bookIDs.isEmpty ? "0" : "book.id IN \(sql: sqlList(Array(bookIDs)))")
        }
        if let shelf = f.shelfID {
            clauses.append("book.id IN (SELECT bookId FROM shelfBook WHERE shelfId = \(shelf))")
        }
        if let attention = f.attention {
            clauses.append(attention.clause)
        }
        for key in f.customColumns.keys.sorted() {
            guard let values = f.customColumns[key], !values.isEmpty else { continue }
            let sorted = values.sorted()
            let items: SQL = sorted.map { "instr(',' || value || ',', \(",\($0),")) > 0" as SQL }.joined(separator: " OR ")
            clauses.append("""
                book.id IN (SELECT bookId FROM bookCustomColumn WHERE key = \(key) AND (value IN \(sorted) OR \(items)))
                """)
        }
        switch f.read {
        case .read: clauses.append("book.isRead = 1")
        case .unread: clauses.append("book.isRead = 0")
        case nil: break
        }
        switch f.archived {
        case .hide: clauses.append("book.isArchived = 0")
        case .only: clauses.append("book.isArchived = 1")
        case .include: break
        }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard let pattern = FTS5Pattern(matchingAllPrefixesIn: trimmed) else { return nil }
            clauses.append("book.id IN (SELECT rowid FROM bookSearch WHERE bookSearch MATCH \(pattern))")
        }
        return clauses.isEmpty ? "1" : clauses.map { "(\($0))" as SQL }.joined(separator: " AND ")
    }

    /// The ORDER BY clause (without the keyword). Ties break on id for stable paging.
    func orderClause() -> String {
        let direction = ascending ? "ASC" : "DESC"
        let collate = "COLLATE swiftLocalizedStandardCompare"
        switch sort {
        case .dateAdded:
            return "book.dateAdded \(direction), book.id \(direction)"
        case .title:
            return "book.titleSort \(collate) \(direction), book.id \(direction)"
        case .author:
            return "book.authorSort \(collate) \(direction), book.titleSort \(collate) \(direction), book.id \(direction)"
        case .series:
            return "series.name IS NULL, series.name \(collate) \(direction), book.seriesIndex \(direction), book.titleSort \(collate) \(direction), book.id \(direction)"
        }
    }
}
