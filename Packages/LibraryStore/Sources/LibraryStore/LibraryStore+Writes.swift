import Foundation
import GRDB

extension LibraryStore {
    // MARK: - Generations (delete detection)

    /// Starts a new full-sync generation and returns it. Every book a full sync upserts is
    /// stamped with the generation; when the pass completes, `deleteBooks(notSeenIn:)` removes
    /// the books it did not see. Other writes stamp the current generation so they are not deleted.
    public func beginGeneration() throws -> Int64 {
        try writer.write { db in
            let next = try Self.currentGeneration(db) + 1
            try Self.setSyncValue(String(next), for: Self.generationKey, in: db)
            return next
        }
    }

    /// The most recently started generation (0 before the first full sync).
    public func currentGeneration() throws -> Int64 {
        try writer.read(Self.currentGeneration)
    }

    static let generationKey = "store.generation"

    static func currentGeneration(_ db: Database) throws -> Int64 {
        try String.fetchOne(db, sql: "SELECT value FROM syncState WHERE key = ?", arguments: [generationKey])
            .flatMap(Int64.init) ?? 0
    }

    // MARK: - Books

    /// Inserts or updates books from the listing, in one transaction.
    ///
    /// Unchanged books (same `listingHash`) are only re-stamped. Changed books get their link
    /// rows, custom columns and search row rewritten; enrichment fields (pubdate, rating,
    /// formats, identifiers) are kept.
    /// - Parameter generation: the full-sync generation to stamp; `nil` stamps the current one.
    @discardableResult
    public func upsertBooks(_ books: [BookInput], generation: Int64? = nil) throws -> UpsertResult {
        guard !books.isEmpty else { return UpsertResult() }
        return try writer.write { db in
            let stamp = try generation ?? Self.currentGeneration(db)
            var result = UpsertResult()
            var ids = Cache()
            let existing = try Dictionary(
                Row.fetchAll(db, sql: "SELECT id, listingHash FROM book WHERE id IN (\(books.map { String($0.id) }.joined(separator: ",")))")
                    .map { (row: Row) -> (Int, String) in (row["id"], row["listingHash"]) },
                uniquingKeysWith: { first, _ in first }
            )
            for book in books {
                let hash = book.listingHash
                if existing[book.id] == hash {
                    try db.execute(sql: "UPDATE book SET seenGeneration = MAX(seenGeneration, ?) WHERE id = ?", arguments: [stamp, book.id])
                    result.unchanged += 1
                    continue
                }
                if existing[book.id] == nil { result.inserted += 1 } else { result.updated += 1 }
                try Self.writeListing(book, hash: hash, stamp: stamp, ids: &ids, db: db)
            }
            if result.updated > 0 { try Self.pruneOrphans(db) }
            return result
        }
    }

    /// Number of books stamped with `generation` or later (seen by a full-sync pass, or written since).
    public func seenBookCount(generation: Int64) throws -> Int {
        try writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM book WHERE seenGeneration >= ?", arguments: [generation]) ?? 0
        }
    }

    /// Removes books not stamped with `generation` or later (after a complete full-sync pass)
    /// and prunes authors, tags, series, publishers and languages no book uses any more.
    /// Returns the number of books removed.
    @discardableResult
    public func deleteBooks(notSeenIn generation: Int64) throws -> Int {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM bookSearch WHERE rowid IN (SELECT id FROM book WHERE seenGeneration < ?)", arguments: [generation])
            try db.execute(sql: "DELETE FROM book WHERE seenGeneration < ?", arguments: [generation])
            let removed = db.changesCount
            try Self.pruneOrphans(db)
            return removed
        }
    }

    /// Removes specific books (e.g. after a delete in the app).
    public func deleteBooks(ids: [Int]) throws {
        guard !ids.isEmpty else { return }
        try writer.write { db in
            try db.execute(sql: "DELETE FROM bookSearch WHERE rowid IN \(sqlList(ids))")
            try db.execute(sql: "DELETE FROM book WHERE id IN \(sqlList(ids))")
            try Self.pruneOrphans(db)
        }
    }

    /// Which of `ids` are already stored.
    public func existingBookIDs(among ids: [Int]) throws -> Set<Int> {
        guard !ids.isEmpty else { return [] }
        return try writer.read { db in
            Set(try Int.fetchAll(db, sql: "SELECT id FROM book WHERE id IN \(sqlList(ids))"))
        }
    }

    /// The uuid → id map of every stored book (to resolve OPDS entries without an id link).
    public func bookIDsByUUID() throws -> [String: Int] {
        try writer.read { db in
            Dictionary(try Row.fetchAll(db, sql: "SELECT uuid, id FROM book").map { ($0["uuid"], $0["id"]) },
                       uniquingKeysWith: { first, _ in first })
        }
    }

    // MARK: - Enrichment

    /// Applies enrichment results. Inputs for books that are not stored are ignored.
    public func applyEnrichment(_ inputs: [EnrichmentInput], at date: Date = Date()) throws {
        guard !inputs.isEmpty else { return }
        try writer.write { db in
            var ids = Cache()
            for input in inputs {
                guard let hash = try String.fetchOne(db, sql: "SELECT listingHash FROM book WHERE id = ?", arguments: [input.bookID]) else { continue }
                switch input.source {
                case .opds:
                    // Left alone if another row still has the uuid (a deleted book's, pruned later).
                    if let uuid = input.uuid {
                        try db.execute(sql: "UPDATE OR IGNORE book SET uuid = ? WHERE id = ? AND uuid LIKE ?",
                                       arguments: [uuid, input.bookID, BookInput.placeholderUUIDPrefix + "%"])
                    }
                    try db.execute(sql: "UPDATE book SET pubdate = ? WHERE id = ?", arguments: [input.pubdate, input.bookID])
                    try db.execute(sql: """
                        INSERT INTO bookEnrichment(bookId, opdsAt) VALUES (?, ?)
                        ON CONFLICT(bookId) DO UPDATE SET opdsAt = excluded.opdsAt
                        """, arguments: [input.bookID, date])
                case .details:
                    try db.execute(sql: "UPDATE book SET pubdate = ?, rating = ?, lastModified = ? WHERE id = ?",
                                   arguments: [input.pubdate, input.rating, input.lastModified, input.bookID])
                    try db.execute(sql: """
                        INSERT INTO bookEnrichment(bookId, detailsAt, detailsListingHash) VALUES (?, ?, ?)
                        ON CONFLICT(bookId) DO UPDATE SET detailsAt = excluded.detailsAt, detailsListingHash = excluded.detailsListingHash
                        """, arguments: [input.bookID, date, hash])
                }
                if let tags = input.exactTags, try Self.storedTags(bookID: input.bookID, db: db) != Self.cleanedNames(tags) {
                    try Self.replaceLinks(bookID: input.bookID, names: tags, table: "tag", ids: &ids, db: db)
                    try Self.refreshSearchRow(bookID: input.bookID, db: db)
                }
                try db.execute(sql: "DELETE FROM bookFormat WHERE bookId = ?", arguments: [input.bookID])
                for format in Self.unique(input.formats, by: \.format) {
                    try db.execute(sql: "INSERT INTO bookFormat(bookId, format, size, modified) VALUES (?, ?, ?, ?)",
                                   arguments: [input.bookID, format.format, format.size, format.modified])
                }
            }
            try Self.pruneOrphans(db)
        }
    }

    /// Records that `/ajax/book` had nothing for a book (so it is not fetched again until its listing changes).
    public func markDetailsUnavailable(bookID: Int, at date: Date = Date()) throws {
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO bookEnrichment(bookId, detailsAt, detailsListingHash)
                SELECT id, ?, listingHash FROM book WHERE id = ?
                ON CONFLICT(bookId) DO UPDATE SET detailsAt = excluded.detailsAt, detailsListingHash = excluded.detailsListingHash
                """, arguments: [date, bookID])
        }
    }

    /// Books whose per-book details are missing, stale (listing changed since) or older than
    /// `refreshBefore`, newest first.
    public func booksNeedingDetails(refreshBefore: Date?, limit: Int = .max) throws -> [BookReference] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT book.id, book.uuid FROM book
                LEFT JOIN bookEnrichment e ON e.bookId = book.id
                WHERE e.detailsAt IS NULL
                   OR e.detailsListingHash IS NOT book.listingHash
                   OR (? IS NOT NULL AND e.detailsAt < ?)
                ORDER BY book.dateAdded DESC, book.id DESC
                LIMIT ?
                """, arguments: [refreshBefore, refreshBefore, limit])
                .map { BookReference(id: $0["id"], uuid: $0["uuid"]) }
        }
    }

    /// Books whose details are missing or stale (listing changed since), newest first, followed
    /// by at most `refreshLimit` books whose details are older than `refreshBefore`, oldest
    /// details first. The limit spreads the periodic refresh: a library fetched in one go would
    /// otherwise fall due all at once (release plan 1.4, docs/PERFORMANCE.md).
    public func booksNeedingDetails(refreshBefore: Date, refreshLimit: Int) throws -> [BookReference] {
        try writer.read { db in
            let needed = try Row.fetchAll(db, sql: """
                SELECT book.id, book.uuid FROM book
                LEFT JOIN bookEnrichment e ON e.bookId = book.id
                WHERE e.detailsAt IS NULL OR e.detailsListingHash IS NOT book.listingHash
                ORDER BY book.dateAdded DESC, book.id DESC
                """)
            let due = refreshLimit <= 0 ? [] : try Row.fetchAll(db, sql: """
                SELECT book.id, book.uuid FROM book
                JOIN bookEnrichment e ON e.bookId = book.id
                WHERE e.detailsAt IS NOT NULL AND e.detailsListingHash IS book.listingHash AND e.detailsAt < ?
                ORDER BY e.detailsAt ASC, book.id ASC
                LIMIT ?
                """, arguments: [refreshBefore, refreshLimit])
            return (needed + due).map { BookReference(id: $0["id"], uuid: $0["uuid"]) }
        }
    }

    /// Replaces a book's identifiers (from the edit form).
    public func setIdentifiers(_ identifiers: [(type: String, value: String)], bookID: Int, at date: Date = Date()) throws {
        try writer.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM book WHERE id = ?", arguments: [bookID]) == true else { return }
            try db.execute(sql: "DELETE FROM bookIdentifier WHERE bookId = ?", arguments: [bookID])
            for identifier in identifiers {
                try db.execute(sql: "INSERT OR REPLACE INTO bookIdentifier(bookId, type, value) VALUES (?, ?, ?)",
                               arguments: [bookID, identifier.type.lowercased(), identifier.value])
            }
            try db.execute(sql: """
                INSERT INTO bookEnrichment(bookId, identifiersAt) VALUES (?, ?)
                ON CONFLICT(bookId) DO UPDATE SET identifiersAt = excluded.identifiersAt
                """, arguments: [bookID, date])
        }
    }

    // MARK: - Shelves

    /// Replaces the stored shelves with `shelves`. Shelves not listed are removed. For a shelf
    /// whose `bookIDs` is `nil` the stored membership is kept; book ids that are not stored are skipped.
    public func replaceShelves(_ shelves: [ShelfInput]) throws {
        try writer.write { db in
            var keep: [Int64] = []
            for (position, shelf) in shelves.enumerated() {
                try db.execute(sql: """
                    INSERT INTO shelf(serverId, kind, name, isPublic, icon, position) VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(kind, serverId) DO UPDATE SET name = excluded.name, isPublic = excluded.isPublic,
                        icon = excluded.icon, position = excluded.position
                    """, arguments: [shelf.serverID, shelf.kind.rawValue, shelf.name, shelf.isPublic, shelf.icon, position])
                guard let localID = try Int64.fetchOne(db, sql: "SELECT id FROM shelf WHERE kind = ? AND serverId = ?",
                                                       arguments: [shelf.kind.rawValue, shelf.serverID]) else { continue }
                keep.append(localID)
                guard let bookIDs = shelf.bookIDs else { continue }
                try db.execute(sql: "DELETE FROM shelfBook WHERE shelfId = ?", arguments: [localID])
                for (index, bookID) in bookIDs.enumerated() {
                    try db.execute(sql: """
                        INSERT OR IGNORE INTO shelfBook(shelfId, bookId, position)
                        SELECT ?, id, ? FROM book WHERE id = ?
                        """, arguments: [localID, index, bookID])
                }
            }
            if keep.isEmpty {
                try db.execute(sql: "DELETE FROM shelf")
            } else {
                try db.execute(sql: "DELETE FROM shelf WHERE id NOT IN \(sqlList(keep))")
            }
        }
    }

    // MARK: - Internals

    /// Ids of name rows (`author`, `tag`, …) created or looked up within one transaction.
    struct Cache {
        var ids: [String: Int64] = [:]
    }

    static func nameID(_ name: String, table: String, ids: inout Cache, db: Database) throws -> Int64? {
        let key = table + "\u{1F}" + name.lowercased()
        if let cached = ids.ids[key] { return cached }
        try db.execute(sql: "INSERT INTO \(table)(name) VALUES (?) ON CONFLICT(name) DO NOTHING", arguments: [name])
        let id = try Int64.fetchOne(db, sql: "SELECT id FROM \(table) WHERE name = ?", arguments: [name])
        ids.ids[key] = id
        return id
    }

    static func writeListing(_ book: BookInput, hash: String, stamp: Int64, ids: inout Cache, db: Database) throws {
        // A uuid now belonging to a different id means the old row is gone on the server.
        try db.execute(sql: "DELETE FROM bookSearch WHERE rowid IN (SELECT id FROM book WHERE uuid = ? AND id != ?)", arguments: [book.uuid, book.id])
        try db.execute(sql: "DELETE FROM book WHERE uuid = ? AND id != ?", arguments: [book.uuid, book.id])

        let seriesID = try book.series.flatMap { try nameID($0, table: "series", ids: &ids, db: db) }
        try db.execute(sql: """
            INSERT INTO book(id, uuid, title, titleSort, authorSort, authorsDisplay, seriesId, seriesIndex, comments,
                             hasCover, isbn, path, dateAdded, isArchived, isRead, fileCount, listingHash, seenGeneration)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                uuid = CASE WHEN excluded.uuid LIKE '\(BookInput.placeholderUUIDPrefix)%' AND book.dateAdded IS excluded.dateAdded
                            THEN book.uuid ELSE excluded.uuid END,
                title = excluded.title, titleSort = excluded.titleSort,
                authorSort = excluded.authorSort, authorsDisplay = excluded.authorsDisplay,
                seriesId = excluded.seriesId, seriesIndex = excluded.seriesIndex, comments = excluded.comments,
                hasCover = excluded.hasCover, isbn = excluded.isbn, path = excluded.path,
                dateAdded = excluded.dateAdded, isArchived = excluded.isArchived, isRead = excluded.isRead,
                fileCount = excluded.fileCount, listingHash = excluded.listingHash,
                seenGeneration = MAX(book.seenGeneration, excluded.seenGeneration)
            """, arguments: [
                book.id, book.uuid, book.title, book.titleSort, book.authorSort, book.authors.joined(separator: " & "),
                seriesID, book.series == nil ? nil : book.seriesIndex, book.comments, book.hasCover, book.isbn, book.path,
                book.dateAdded, book.isArchived, book.isRead, book.fileCount, hash, stamp,
            ])

        try replaceLinks(bookID: book.id, names: book.authors, table: "author", ids: &ids, db: db)
        try replaceLinks(bookID: book.id, names: book.tags, table: "tag", ids: &ids, db: db)
        try replaceLinks(bookID: book.id, names: book.publishers, table: "publisher", ids: &ids, db: db)
        try replaceLinks(bookID: book.id, names: book.languages, table: "language", ids: &ids, db: db)

        try db.execute(sql: "DELETE FROM bookCustomColumn WHERE bookId = ?", arguments: [book.id])
        for column in unique(book.customColumns, by: \.key) {
            try db.execute(sql: "INSERT INTO bookCustomColumn(bookId, key, label, value) VALUES (?, ?, ?, ?)",
                           arguments: [book.id, column.key, column.label, column.value])
        }
        try refreshSearchRow(bookID: book.id, db: db)
    }

    /// A book's tag names in their stored order.
    static func storedTags(bookID: Int, db: Database) throws -> [String] {
        try String.fetchAll(db, sql: """
            SELECT tag.name FROM bookTag JOIN tag ON tag.id = bookTag.tagId WHERE bookTag.bookId = ? ORDER BY bookTag.position
            """, arguments: [bookID])
    }

    /// The names `replaceLinks` would store: trimmed, without empty ones, first of each kept.
    static func cleanedNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func replaceLinks(bookID: Int, names: [String], table: String, ids: inout Cache, db: Database) throws {
        let link = "book" + table.prefix(1).uppercased() + table.dropFirst()
        try db.execute(sql: "DELETE FROM \(link) WHERE bookId = ?", arguments: [bookID])
        var seen = Set<Int64>()
        for (position, name) in names.enumerated() {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let id = try nameID(trimmed, table: table, ids: &ids, db: db), seen.insert(id).inserted else { continue }
            try db.execute(sql: "INSERT INTO \(link)(bookId, \(table)Id, position) VALUES (?, ?, ?)", arguments: [bookID, id, position])
        }
    }

    /// Rebuilds a book's FTS row from the stored tables.
    static func refreshSearchRow(bookID: Int, db: Database) throws {
        try db.execute(sql: "DELETE FROM bookSearch WHERE rowid = ?", arguments: [bookID])
        guard let row = try Row.fetchOne(db, sql: """
            SELECT book.title, book.authorsDisplay, book.comments, series.name AS seriesName,
                   (SELECT group_concat(tag.name, ' ') FROM bookTag JOIN tag ON tag.id = bookTag.tagId WHERE bookTag.bookId = book.id) AS tags
            FROM book LEFT JOIN series ON series.id = book.seriesId WHERE book.id = ?
            """, arguments: [bookID]) else { return }
        let comments: String? = row["comments"]
        try db.execute(sql: "INSERT INTO bookSearch(rowid, title, authors, series, tags, description) VALUES (?, ?, ?, ?, ?, ?)",
                       arguments: [bookID, row["title"] as String?, row["authorsDisplay"] as String?, row["seriesName"] as String?,
                                   row["tags"] as String?, comments.map(HTMLText.plainText)])
    }

    static func pruneOrphans(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM author WHERE id NOT IN (SELECT authorId FROM bookAuthor)")
        try db.execute(sql: "DELETE FROM tag WHERE id NOT IN (SELECT tagId FROM bookTag)")
        try db.execute(sql: "DELETE FROM publisher WHERE id NOT IN (SELECT publisherId FROM bookPublisher)")
        try db.execute(sql: "DELETE FROM language WHERE id NOT IN (SELECT languageId FROM bookLanguage)")
        try db.execute(sql: "DELETE FROM series WHERE id NOT IN (SELECT seriesId FROM book WHERE seriesId IS NOT NULL)")
    }

    static func unique<T, K: Hashable>(_ items: [T], by key: KeyPath<T, K>) -> [T] {
        var seen = Set<K>()
        return items.filter { seen.insert($0[keyPath: key]).inserted }
    }
}

/// `(1,2,3)` for integer lists (safe to inline: integers only).
func sqlList<T: BinaryInteger>(_ values: [T]) -> String {
    "(" + values.map { String($0) }.joined(separator: ",") + ")"
}

/// Strips HTML for the search index and for previews.
public enum HTMLText {
    public static func plainText(_ html: String) -> String {
        var out = ""
        var inTag = false
        for character in html {
            switch character {
            case "<": inTag = true; out.append(" ")
            case ">": inTag = false
            default: if !inTag { out.append(character) }
            }
        }
        return out
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    /// Plain text with runs of whitespace collapsed, for showing a description in a few lines.
    public static func preview(_ html: String) -> String {
        plainText(html).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
