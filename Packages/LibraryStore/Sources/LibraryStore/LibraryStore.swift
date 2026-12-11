import Foundation
import GRDB
import os

/// The local index of the CWA library: a GRDB database with books, their related values,
/// shelves, enrichment bookkeeping, an FTS5 search index and sync state.
///
/// All filtering, sorting and search in the app run against this store, so browsing never
/// waits on the network. The sync engine (`LibrarySync`) is the only writer apart from
/// write-through after edits.
///
/// Thread-safe: every method may be called from any task.
public final class LibraryStore: Sendable {
    /// The underlying GRDB connection (a `DatabasePool` on disk, a `DatabaseQueue` in memory).
    let writer: any DatabaseWriter
    let logger = Logger(subsystem: "com.jackabee.colophon", category: "LibraryStore")

    /// Opens (creating if needed) the database at `url` and migrates it.
    public convenience init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        let pool = try DatabasePool(path: url.path, configuration: configuration)
        try self.init(writer: pool)
    }

    /// An empty in-memory store (tests, previews).
    public static func inMemory() throws -> LibraryStore {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        return try LibraryStore(writer: DatabaseQueue(configuration: configuration))
    }

    init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Schema.migrator.migrate(writer)
    }

    /// Where the app keeps its database: inside the App Group container when the group is
    /// available (so the share extension and widget can read it), otherwise in the app's own
    /// Application Support directory.
    public static func defaultDatabaseURL(appGroupIdentifier: String?) throws -> URL {
        let base: URL
        if let appGroupIdentifier,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            base = container.appendingPathComponent("Library/Application Support", isDirectory: true)
        } else {
            base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        }
        return base.appendingPathComponent("Colophon/library.sqlite")
    }

    /// Deletes every row (sign-out) and leaves an empty, migrated database. The wishlist is the
    /// user's own data, not a copy of the server's, so it is kept unless `keepingWishlist` is
    /// false; its links to library books are dropped (acquired items stay acquired).
    /// Writes a consistent copy of the whole database to a new file at `url` (benchmarks keep a
    /// synced library to start later runs from).
    public func copyDatabase(to url: URL) throws {
        let copy = try DatabaseQueue(path: url.path)
        try writer.backup(to: copy)
    }

    public func eraseAll(keepingWishlist: Bool = true) throws {
        let wishlist = keepingWishlist ? try wishlistItems() : []
        try writer.erase()
        try Schema.migrator.migrate(writer)
        guard !wishlist.isEmpty else { return }
        try writer.write { db in
            for item in wishlist {
                try Self.insert(db, item: item, acquiredBookID: nil)
            }
        }
    }

    // MARK: - Sync state

    /// Reads a sync-state value (see `SyncStateKey` in LibrarySync for the keys in use).
    public func syncValue(_ key: String) throws -> String? {
        try writer.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM syncState WHERE key = ?", arguments: [key])
        }
    }

    /// Writes (or with `nil`, removes) a sync-state value.
    public func setSyncValue(_ value: String?, for key: String) throws {
        try writer.write { db in
            try Self.setSyncValue(value, for: key, in: db)
        }
    }

    static func setSyncValue(_ value: String?, for key: String, in db: Database) throws {
        if let value {
            try db.execute(sql: "INSERT INTO syncState(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           arguments: [key, value])
        } else {
            try db.execute(sql: "DELETE FROM syncState WHERE key = ?", arguments: [key])
        }
    }

    /// A date stored as a sync-state value.
    public func syncDate(_ key: String) throws -> Date? {
        try syncValue(key).flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
    }

    /// Stores a date as a sync-state value.
    public func setSyncDate(_ date: Date?, for key: String) throws {
        try setSyncValue(date.map { String($0.timeIntervalSince1970) }, for: key)
    }
}
