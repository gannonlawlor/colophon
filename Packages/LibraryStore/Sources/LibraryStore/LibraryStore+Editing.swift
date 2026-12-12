import Foundation
import GRDB

/// Identifies the user's private Favorites shelf on the server (matches both "Favorites" and
/// "Favourites", case-insensitively, and ignores public or magic shelves).
public enum FavoritesShelf {
    /// Name used when Colophon creates the shelf on the server.
    public static let defaultName = "Favorites"

    /// True when `name` matches "Favorites" or "Favourites" (case-insensitive, trimmed).
    public static func isNameMatch(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "favorites" || lower == "favourites"
    }

    /// True when `shelf` is a private regular shelf matching the favorites name.
    public static func isMatch(_ shelf: ShelfSummary) -> Bool {
        shelf.kind == .regular && !shelf.isPublic && isNameMatch(shelf.name)
    }
}

/// A book's per-user state flags.
public struct BookState: Sendable, Hashable {
    public var isRead: Bool
    public var isArchived: Bool

    public init(isRead: Bool, isArchived: Bool) {
        self.isRead = isRead
        self.isArchived = isArchived
    }
}

/// Writes made by the app's own edits (Phase 3): optimistic state changes with rollback, and
/// shelf changes applied after the server confirmed them.
extension LibraryStore {
    // MARK: - Read / archived

    /// The stored read and archived flags of a book, `nil` when it is not stored.
    public func bookState(id: Int) throws -> BookState? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT isRead, isArchived FROM book WHERE id = ?", arguments: [id])
                .map { BookState(isRead: $0["isRead"], isArchived: $0["isArchived"]) }
        }
    }

    /// Sets the read and/or archived flag of a book (an optimistic update or its rollback) and
    /// returns the previous state. The listing fingerprint is replaced, so the next listing row
    /// for the book is always written, whatever it says; the details stay current.
    @discardableResult
    public func setBookState(id: Int, isRead: Bool? = nil, isArchived: Bool? = nil) throws -> BookState? {
        try writer.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT isRead, isArchived, listingHash FROM book WHERE id = ?", arguments: [id]) else {
                return nil
            }
            let previous = BookState(isRead: row["isRead"], isArchived: row["isArchived"])
            let oldHash: String = row["listingHash"]
            let newHash = "local-" + UUID().uuidString
            try db.execute(sql: "UPDATE book SET isRead = ?, isArchived = ?, listingHash = ? WHERE id = ?",
                           arguments: [isRead ?? previous.isRead, isArchived ?? previous.isArchived, newHash, id])
            try db.execute(sql: "UPDATE bookEnrichment SET detailsListingHash = ? WHERE bookId = ? AND detailsListingHash = ?",
                           arguments: [newHash, id, oldHash])
            return previous
        }
    }

    // MARK: - Shelves

    /// Adds a book to a stored shelf (at the end). No-op when either is not stored.
    public func addBook(_ bookID: Int, toShelf serverID: Int) throws {
        try writer.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO shelfBook(shelfId, bookId, position)
                SELECT shelf.id, book.id, (SELECT COALESCE(MAX(position), -1) + 1 FROM shelfBook WHERE shelfId = shelf.id)
                FROM shelf, book WHERE shelf.kind = 'regular' AND shelf.serverId = ? AND book.id = ?
                """, arguments: [serverID, bookID])
        }
    }

    /// Removes a book from a stored shelf.
    public func removeBook(_ bookID: Int, fromShelf serverID: Int) throws {
        try writer.write { db in
            try db.execute(sql: """
                DELETE FROM shelfBook WHERE bookId = ?
                AND shelfId IN (SELECT id FROM shelf WHERE kind = 'regular' AND serverId = ?)
                """, arguments: [bookID, serverID])
        }
    }

    /// Replaces the membership of one regular shelf (book ids that are not stored are skipped).
    public func setShelfBooks(_ bookIDs: [Int], shelf serverID: Int) throws {
        try writer.write { db in
            guard let localID = try Int64.fetchOne(db, sql: "SELECT id FROM shelf WHERE kind = 'regular' AND serverId = ?",
                                                   arguments: [serverID]) else { return }
            try db.execute(sql: "DELETE FROM shelfBook WHERE shelfId = ?", arguments: [localID])
            for (index, bookID) in bookIDs.enumerated() {
                try db.execute(sql: "INSERT OR IGNORE INTO shelfBook(shelfId, bookId, position) SELECT ?, id, ? FROM book WHERE id = ?",
                               arguments: [localID, index, bookID])
            }
        }
    }

    /// Server ids of the regular shelves a book is stored on.
    public func shelfServerIDs(containing bookID: Int) throws -> Set<Int> {
        try writer.read { db in
            Set(try Int.fetchAll(db, sql: """
                SELECT shelf.serverId FROM shelfBook JOIN shelf ON shelf.id = shelfBook.shelfId
                WHERE shelf.kind = 'regular' AND shelfBook.bookId = ?
                """, arguments: [bookID]))
        }
    }

    /// Ids of the books stored on a regular shelf, in shelf order.
    public func shelfBookIDs(shelf serverID: Int) throws -> [Int] {
        try writer.read { db in
            try Int.fetchAll(db, sql: """
                SELECT shelfBook.bookId FROM shelfBook JOIN shelf ON shelf.id = shelfBook.shelfId
                WHERE shelf.kind = 'regular' AND shelf.serverId = ? ORDER BY shelfBook.position
                """, arguments: [serverID])
        }
    }

    // MARK: - Favorites

    /// The user's private Favorites shelf (`nil` until one exists).
    public func favoritesShelf() throws -> ShelfSummary? {
        try writer.read(Self.favoritesShelf)
    }

    /// Book ids on the user's private Favorites shelf (empty when no shelf exists).
    public func favoriteBookIDs() throws -> Set<Int> {
        try writer.read(Self.favoriteBookIDs)
    }

    static func favoritesShelf(_ db: Database) throws -> ShelfSummary? {
        try Row.fetchOne(db, sql: """
            SELECT shelf.*, (SELECT COUNT(*) FROM shelfBook WHERE shelfBook.shelfId = shelf.id) AS bookCount
            FROM shelf
            WHERE shelf.kind = 'regular' AND shelf.isPublic = 0
              AND LOWER(TRIM(shelf.name)) IN ('favorites', 'favourites')
            ORDER BY CASE WHEN LOWER(TRIM(shelf.name)) = 'favorites' THEN 0 ELSE 1 END, shelf.position
            LIMIT 1
            """).flatMap(shelfSummary)
    }

    static func favoriteBookIDs(_ db: Database) throws -> Set<Int> {
        guard let shelf = try favoritesShelf(db) else { return [] }
        return Set(try Int.fetchAll(db, sql: "SELECT bookId FROM shelfBook WHERE shelfId = ?", arguments: [shelf.id]))
    }
}
