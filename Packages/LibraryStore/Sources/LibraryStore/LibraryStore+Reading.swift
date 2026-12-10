import Foundation
import GRDB

/// A book file kept on this device for the in-app reader.
public struct DownloadedBookRecord: Sendable, Hashable {
    public var bookID: Int
    /// Upper-case calibre format: `KEPUB`, `EPUB` or `PDF`.
    public var format: String
    /// The file's name inside the book's folder of the app's Books directory.
    public var fileName: String
    public var fileSize: Int64
    public var downloadedAt: Date
    /// The book's `lastModified` when it was downloaded (a newer one may mean a new file).
    public var bookLastModified: Date?

    public init(bookID: Int, format: String, fileName: String, fileSize: Int64, downloadedAt: Date, bookLastModified: Date? = nil) {
        self.bookID = bookID
        self.format = format
        self.fileName = fileName
        self.fileSize = fileSize
        self.downloadedAt = downloadedAt
        self.bookLastModified = bookLastModified
    }

    init(row: Row) {
        self.init(bookID: row["bookId"], format: row["format"], fileName: row["fileName"], fileSize: row["fileSize"],
                  downloadedAt: row["downloadedAt"], bookLastModified: row["bookLastModified"])
    }
}

/// Where the reader is in a book, as Kobo would say it.
public enum ReadingStatus: String, Sendable, Hashable, Codable {
    case readyToRead
    case reading
    case finished
}

/// The reader's position in one book.
public struct ReadingProgressRecord: Sendable, Hashable {
    public var bookID: Int
    /// The Readium locator (JSON) for an exact local restore.
    public var locatorJSON: String?
    /// The chapter file's path inside the EPUB (Kobo's `Location.Source`).
    public var koboSource: String?
    /// The `koboSpan` id at the top of the page (`kobo.12.3`), KEPUB only.
    public var koboSpanID: String?
    /// Progress through the book, 0–100.
    public var progressPercent: Double?
    /// Progress through the chapter file, 0–100.
    public var chapterProgressPercent: Double?
    public var chapterTitle: String?
    public var status: ReadingStatus
    /// When this device last changed the position.
    public var localUpdatedAt: Date
    /// When the position last matched the server (pushed or pulled).
    public var serverSyncedAt: Date?
    /// The server's `PriorityTimestamp` at that moment.
    public var serverPriorityTimestamp: Date?
    /// The position changed here and the server has not stored it yet.
    public var needsPush: Bool
    public var lastOpenedAt: Date?

    public init(bookID: Int, locatorJSON: String? = nil, koboSource: String? = nil, koboSpanID: String? = nil,
                progressPercent: Double? = nil, chapterProgressPercent: Double? = nil, chapterTitle: String? = nil,
                status: ReadingStatus = .reading, localUpdatedAt: Date = Date(), serverSyncedAt: Date? = nil,
                serverPriorityTimestamp: Date? = nil, needsPush: Bool = false, lastOpenedAt: Date? = nil) {
        self.bookID = bookID
        self.locatorJSON = locatorJSON
        self.koboSource = koboSource
        self.koboSpanID = koboSpanID
        self.progressPercent = progressPercent
        self.chapterProgressPercent = chapterProgressPercent
        self.chapterTitle = chapterTitle
        self.status = status
        self.localUpdatedAt = localUpdatedAt
        self.serverSyncedAt = serverSyncedAt
        self.serverPriorityTimestamp = serverPriorityTimestamp
        self.needsPush = needsPush
        self.lastOpenedAt = lastOpenedAt
    }

    init(row: Row) {
        self.init(
            bookID: row["bookId"], locatorJSON: row["locatorJSON"], koboSource: row["koboSource"], koboSpanID: row["koboSpanID"],
            progressPercent: row["progressPercent"], chapterProgressPercent: row["chapterProgressPercent"],
            chapterTitle: row["chapterTitle"], status: ReadingStatus(rawValue: row["status"]) ?? .reading,
            localUpdatedAt: row["localUpdatedAt"], serverSyncedAt: row["serverSyncedAt"],
            serverPriorityTimestamp: row["serverPriorityTimestamp"], needsPush: row["needsPush"], lastOpenedAt: row["lastOpenedAt"]
        )
    }
}

/// What the library screens show about reading: progress badges, downloaded books and the
/// "Continue Reading" row.
public struct ReadingOverview: Sendable, Hashable {
    /// Progress (0–100) of books started or finished here or on the Kobo.
    public var progress: [Int: Double]
    public var finished: Set<Int>
    public var downloaded: [Int: DownloadedBookRecord]
    /// Books being read, most recently opened first.
    public var continueReading: [BookListItem]
    /// Positions still to be sent to the server.
    public var pendingPushCount: Int

    public init(progress: [Int: Double] = [:], finished: Set<Int> = [], downloaded: [Int: DownloadedBookRecord] = [:],
                continueReading: [BookListItem] = [], pendingPushCount: Int = 0) {
        self.progress = progress
        self.finished = finished
        self.downloaded = downloaded
        self.continueReading = continueReading
        self.pendingPushCount = pendingPushCount
    }

    public static let empty = ReadingOverview()
}

extension LibraryStore {
    // MARK: - Downloaded books

    public func saveDownloadedBook(_ record: DownloadedBookRecord) throws {
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO downloadedBook(bookId, format, fileName, fileSize, downloadedAt, bookLastModified)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(bookId) DO UPDATE SET format = excluded.format, fileName = excluded.fileName,
                    fileSize = excluded.fileSize, downloadedAt = excluded.downloadedAt, bookLastModified = excluded.bookLastModified
                """, arguments: [record.bookID, record.format, record.fileName, record.fileSize, record.downloadedAt, record.bookLastModified])
        }
    }

    public func downloadedBook(id: Int) throws -> DownloadedBookRecord? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM downloadedBook WHERE bookId = ?", arguments: [id]).map(DownloadedBookRecord.init(row:))
        }
    }

    /// Every downloaded book, newest download first.
    public func downloadedBooks() throws -> [DownloadedBookRecord] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM downloadedBook ORDER BY downloadedAt DESC").map(DownloadedBookRecord.init(row:))
        }
    }

    public func removeDownloadedBook(id: Int) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM downloadedBook WHERE bookId = ?", arguments: [id])
        }
    }

    public func observeDownloadedBook(id: Int) -> AsyncThrowingStream<DownloadedBookRecord?, any Error> {
        observe { db in
            try Row.fetchOne(db, sql: "SELECT * FROM downloadedBook WHERE bookId = ?", arguments: [id]).map(DownloadedBookRecord.init(row:))
        }
    }

    // MARK: - Reading progress

    public func readingProgress(bookID: Int) throws -> ReadingProgressRecord? {
        try writer.read { db in try Self.readingProgress(db, bookID: bookID) }
    }

    static func readingProgress(_ db: Database, bookID: Int) throws -> ReadingProgressRecord? {
        try Row.fetchOne(db, sql: "SELECT * FROM readingProgress WHERE bookId = ?", arguments: [bookID]).map(ReadingProgressRecord.init(row:))
    }

    public func observeReadingProgress(bookID: Int) -> AsyncThrowingStream<ReadingProgressRecord?, any Error> {
        observe { db in try Self.readingProgress(db, bookID: bookID) }
    }

    /// Stores the whole record (insert or replace the book's row). Ignored for a book that is no
    /// longer in the index.
    public func saveReadingProgress(_ record: ReadingProgressRecord) throws {
        try writer.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM book WHERE id = ?)", arguments: [record.bookID]) == true else { return }
            try db.execute(sql: """
                INSERT INTO readingProgress(bookId, locatorJSON, koboSource, koboSpanID, progressPercent, chapterProgressPercent,
                    chapterTitle, status, localUpdatedAt, serverSyncedAt, serverPriorityTimestamp, needsPush, lastOpenedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(bookId) DO UPDATE SET locatorJSON = excluded.locatorJSON, koboSource = excluded.koboSource,
                    koboSpanID = excluded.koboSpanID, progressPercent = excluded.progressPercent,
                    chapterProgressPercent = excluded.chapterProgressPercent, chapterTitle = excluded.chapterTitle,
                    status = excluded.status, localUpdatedAt = excluded.localUpdatedAt, serverSyncedAt = excluded.serverSyncedAt,
                    serverPriorityTimestamp = excluded.serverPriorityTimestamp, needsPush = excluded.needsPush,
                    lastOpenedAt = excluded.lastOpenedAt
                """, arguments: [
                    record.bookID, record.locatorJSON, record.koboSource, record.koboSpanID, record.progressPercent,
                    record.chapterProgressPercent, record.chapterTitle, record.status.rawValue, record.localUpdatedAt,
                    record.serverSyncedAt, record.serverPriorityTimestamp, record.needsPush, record.lastOpenedAt,
                ])
        }
    }

    /// The server stored the position this device saved at `localUpdatedAt`. Clears the push
    /// flag only if nothing newer was saved in the meantime (the reader may have moved on while
    /// the request was in flight).
    public func markReadingProgressPushed(bookID: Int, localUpdatedAt: Date, serverTimestamp: Date?, at now: Date = Date()) throws {
        try writer.write { db in
            try db.execute(sql: """
                UPDATE readingProgress SET needsPush = 0, serverSyncedAt = ?, serverPriorityTimestamp = COALESCE(?, serverPriorityTimestamp)
                WHERE bookId = ? AND localUpdatedAt = ?
                """, arguments: [now, serverTimestamp, bookID, localUpdatedAt])
        }
    }

    /// Records when a book was opened in the reader (orders "Continue Reading").
    public func markOpened(bookID: Int, at date: Date = Date()) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE readingProgress SET lastOpenedAt = ? WHERE bookId = ?", arguments: [date, bookID])
        }
    }

    /// Positions changed here that the server has not stored yet, oldest change first.
    public func readingProgressNeedingPush() throws -> [ReadingProgressRecord] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM readingProgress WHERE needsPush = 1 ORDER BY localUpdatedAt")
                .map(ReadingProgressRecord.init(row:))
        }
    }

    /// Forgets a book's position here (the server's position is not changed).
    public func removeReadingProgress(bookID: Int) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM readingProgress WHERE bookId = ?", arguments: [bookID])
        }
    }

    // MARK: - Overview

    public func readingOverview(continueLimit: Int = 20) throws -> ReadingOverview {
        try writer.read { db in try Self.readingOverview(db, continueLimit: continueLimit) }
    }

    public func observeReadingOverview(continueLimit: Int = 20) -> AsyncThrowingStream<ReadingOverview, any Error> {
        observe { db in try Self.readingOverview(db, continueLimit: continueLimit) }
    }

    static func readingOverview(_ db: Database, continueLimit: Int) throws -> ReadingOverview {
        var overview = ReadingOverview()
        for row in try Row.fetchAll(db, sql: "SELECT bookId, progressPercent, status, needsPush FROM readingProgress") {
            let id: Int = row["bookId"]
            let status = ReadingStatus(rawValue: row["status"]) ?? .reading
            if status == .finished { overview.finished.insert(id) }
            if let percent: Double = row["progressPercent"], status != .readyToRead {
                overview.progress[id] = status == .finished ? 100 : percent
            }
            if row["needsPush"] == true { overview.pendingPushCount += 1 }
        }
        for row in try Row.fetchAll(db, sql: "SELECT * FROM downloadedBook") {
            let record = DownloadedBookRecord(row: row)
            overview.downloaded[record.bookID] = record
        }
        overview.continueReading = try Row.fetchAll(db, sql: """
            SELECT \(BookListItem.columns) FROM readingProgress rp
            JOIN book ON book.id = rp.bookId
            LEFT JOIN series ON series.id = book.seriesId
            WHERE rp.status = 'reading' AND rp.lastOpenedAt IS NOT NULL
            ORDER BY rp.lastOpenedAt DESC
            LIMIT ?
            """, arguments: [continueLimit]).map(BookListItem.init(row:))
        return overview
    }
}
