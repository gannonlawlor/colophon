import Foundation
import GRDB

/// Database schema and migrations. Add a new `registerMigration` for every change; never edit
/// a shipped migration.
///
/// Tables (singular names, GRDB convention):
/// - `book`: one row per calibre book; `id` is calibre's book id. Listing fields come from
///   `/ajax/listbooks`; `pubdate`, `rating`, `lastModified` from enrichment.
/// - `author`, `tag`, `series`, `publisher`, `language` + link tables `bookAuthor`, `bookTag`,
///   `bookPublisher`, `bookLanguage` (series is a column on `book`).
/// - `bookFormat`, `bookIdentifier`, `bookCustomColumn`: per-book detail rows.
/// - `shelf` (regular and magic, keyed locally; `serverId` + `kind` is unique) and `shelfBook`.
/// - `bookEnrichment`: when each enrichment source last filled a book (incremental enrichment).
/// - `syncState`: key/value bookkeeping for the sync engine.
/// - `attentionDismissal` (v2): books the user dismissed from a needs-attention rule.
/// - `customColumnDefinition` (v3): custom column definitions from the edit form.
/// - `wishlistItem` (v4): books the user wants, local only (never sent to the server); kept
///   across sign-out (see `LibraryStore.eraseAll`).
/// - `downloadedBook` (v5): book files kept on this device for the reader (the file lives in
///   the app's Books directory; the row says which format and file).
/// - `readingProgress` (v5): the reader's position per book (Readium locator, Kobo span,
///   percentages) and whether it still has to be sent to the server's Kobo reading state.
/// - `bookSearch`: FTS5 index over title, authors, series, tags and description (rowid = book id).
enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "series") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull().unique().collate(.nocase)
            }
            for table in ["author", "tag", "publisher", "language"] {
                try db.create(table: table) { t in
                    t.autoIncrementedPrimaryKey("id")
                    t.column("name", .text).notNull().unique().collate(.nocase)
                }
            }

            try db.create(table: "book") { t in
                t.primaryKey("id", .integer)
                t.column("uuid", .text).notNull().unique()
                t.column("title", .text).notNull()
                t.column("titleSort", .text).notNull()
                t.column("authorSort", .text).notNull()
                t.column("authorsDisplay", .text).notNull()
                t.column("seriesId", .integer).references("series", onDelete: .setNull)
                t.column("seriesIndex", .double)
                t.column("comments", .text)
                t.column("hasCover", .boolean).notNull()
                t.column("isbn", .text)
                t.column("path", .text).notNull()
                t.column("dateAdded", .datetime).notNull()
                t.column("isArchived", .boolean).notNull()
                t.column("isRead", .boolean).notNull()
                t.column("fileCount", .integer).notNull()
                // Enrichment fields.
                t.column("pubdate", .datetime)
                t.column("rating", .integer)
                t.column("lastModified", .datetime)
                // Change detection and delete detection.
                t.column("listingHash", .text).notNull()
                t.column("seenGeneration", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "book_dateAdded", on: "book", columns: ["dateAdded"])
            try db.create(index: "book_seriesId", on: "book", columns: ["seriesId"])
            try db.create(index: "book_seenGeneration", on: "book", columns: ["seenGeneration"])

            for (link, other) in [("bookAuthor", "author"), ("bookTag", "tag"), ("bookPublisher", "publisher"), ("bookLanguage", "language")] {
                try db.create(table: link) { t in
                    t.column("bookId", .integer).notNull().references("book", onDelete: .cascade)
                    t.column("\(other)Id", .integer).notNull().references(other, onDelete: .cascade)
                    t.column("position", .integer).notNull()
                    t.primaryKey(["bookId", "\(other)Id"])
                }
                try db.create(index: "\(link)_\(other)Id", on: link, columns: ["\(other)Id"])
            }

            try db.create(table: "bookFormat") { t in
                t.column("bookId", .integer).notNull().references("book", onDelete: .cascade)
                t.column("format", .text).notNull()
                t.column("size", .integer)
                t.column("modified", .datetime)
                t.primaryKey(["bookId", "format"])
            }
            try db.create(index: "bookFormat_format", on: "bookFormat", columns: ["format"])

            try db.create(table: "bookIdentifier") { t in
                t.column("bookId", .integer).notNull().references("book", onDelete: .cascade)
                t.column("type", .text).notNull()
                t.column("value", .text).notNull()
                t.primaryKey(["bookId", "type"])
            }

            try db.create(table: "bookCustomColumn") { t in
                t.column("bookId", .integer).notNull().references("book", onDelete: .cascade)
                t.column("key", .text).notNull()
                t.column("label", .text)
                t.column("value", .text).notNull()
                t.primaryKey(["bookId", "key"])
            }

            try db.create(table: "shelf") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("serverId", .integer).notNull()
                t.column("kind", .text).notNull()
                t.column("name", .text).notNull()
                t.column("isPublic", .boolean).notNull()
                t.column("icon", .text)
                t.column("position", .integer).notNull()
                t.uniqueKey(["kind", "serverId"])
            }
            try db.create(table: "shelfBook") { t in
                t.column("shelfId", .integer).notNull().references("shelf", onDelete: .cascade)
                t.column("bookId", .integer).notNull().references("book", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.primaryKey(["shelfId", "bookId"])
            }
            try db.create(index: "shelfBook_bookId", on: "shelfBook", columns: ["bookId"])

            try db.create(table: "bookEnrichment") { t in
                t.primaryKey("bookId", .integer).references("book", onDelete: .cascade)
                t.column("opdsAt", .datetime)
                t.column("detailsAt", .datetime)
                t.column("detailsListingHash", .text)
                t.column("identifiersAt", .datetime)
            }

            try db.create(table: "syncState") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }

            try db.create(virtualTable: "bookSearch", using: FTS5()) { t in
                t.tokenizer = .unicode61(diacritics: .remove)
                t.prefixes = [2, 3]
                t.column("title")
                t.column("authors")
                t.column("series")
                t.column("tags")
                t.column("description")
            }
        }
        migrator.registerMigration("v2") { db in
            try db.create(table: "attentionDismissal") { t in
                t.column("bookId", .integer).notNull().references("book", onDelete: .cascade)
                t.column("rule", .text).notNull()
                t.column("dismissedAt", .datetime).notNull()
                t.primaryKey(["bookId", "rule"])
            }
        }
        migrator.registerMigration("v3") { db in
            // Phase 5: custom column definitions read from the edit form (editors only).
            try db.create(table: "customColumnDefinition") { t in
                t.primaryKey("key", .text)
                t.column("label", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("options", .text).notNull().defaults(to: "[]")
                t.column("position", .integer).notNull()
            }
        }
        migrator.registerMigration("v4") { db in
            // Phase 5: the wishlist (ISBN scan). `isbn` is ISBN-13; `acquiredBookId` is the
            // library book that matched it (cleared when that book goes away).
            try db.create(table: "wishlistItem") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("isbn", .text)
                t.column("title", .text).notNull()
                t.column("authors", .text).notNull().defaults(to: "")
                t.column("publisher", .text)
                t.column("year", .integer)
                t.column("coverURL", .text)
                t.column("note", .text)
                t.column("addedAt", .datetime).notNull()
                t.column("acquiredBookId", .integer).references("book", onDelete: .setNull)
                t.column("acquiredAt", .datetime)
            }
            try db.create(index: "wishlistItem_isbn", on: "wishlistItem", columns: ["isbn"], unique: true,
                          condition: Column("isbn") != nil)
        }
        migrator.registerMigration("v5") { db in
            // Phase R1/R2: the in-app reader. Both follow the book (a book deleted on the
            // server loses its local file record and position).
            try db.create(table: "downloadedBook") { t in
                t.primaryKey("bookId", .integer).references("book", onDelete: .cascade)
                t.column("format", .text).notNull()
                t.column("fileName", .text).notNull()
                t.column("fileSize", .integer).notNull()
                t.column("downloadedAt", .datetime).notNull()
                t.column("bookLastModified", .datetime)
            }
            try db.create(table: "readingProgress") { t in
                t.primaryKey("bookId", .integer).references("book", onDelete: .cascade)
                t.column("locatorJSON", .text)
                t.column("koboSource", .text)
                t.column("koboSpanID", .text)
                t.column("progressPercent", .double)
                t.column("chapterProgressPercent", .double)
                t.column("chapterTitle", .text)
                t.column("status", .text).notNull()
                t.column("localUpdatedAt", .datetime).notNull()
                t.column("serverSyncedAt", .datetime)
                t.column("serverPriorityTimestamp", .datetime)
                t.column("needsPush", .boolean).notNull().defaults(to: false)
                t.column("lastOpenedAt", .datetime)
            }
            try db.create(index: "readingProgress_lastOpenedAt", on: "readingProgress", columns: ["lastOpenedAt"])
        }
        return migrator
    }
}
