import Foundation
import Testing
@testable import LibraryStore

@Suite("Reading progress and downloaded books")
struct ReadingStoreTests {
    let store: LibraryStore

    init() throws {
        store = try LibraryStore.inMemory()
        let added = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try store.upsertBooks([
            BookInput(id: 1, uuid: "u1", title: "Emma", titleSort: "Emma", authors: ["Jane Austen"], authorSort: "Austen, Jane", dateAdded: added),
            BookInput(id: 2, uuid: "u2", title: "Kim", titleSort: "Kim", authors: ["Rudyard Kipling"], authorSort: "Kipling, Rudyard", dateAdded: added),
            BookInput(id: 3, uuid: "u3", title: "Dracula", titleSort: "Dracula", authors: ["Bram Stoker"], authorSort: "Stoker, Bram", dateAdded: added),
        ])
    }

    @Test func downloadedBookRoundTrip() throws {
        let record = DownloadedBookRecord(bookID: 1, format: "KEPUB", fileName: "Emma.kepub.epub", fileSize: 1234,
                                          downloadedAt: Date(timeIntervalSince1970: 1_800_000_100))
        try store.saveDownloadedBook(record)
        #expect(try store.downloadedBook(id: 1) == record)
        var replaced = record
        replaced.format = "EPUB"
        try store.saveDownloadedBook(replaced)
        #expect(try store.downloadedBooks() == [replaced])
        try store.removeDownloadedBook(id: 1)
        #expect(try store.downloadedBook(id: 1) == nil)
    }

    @Test func progressRoundTripAndPushFlag() throws {
        let saved = Date(timeIntervalSince1970: 1_800_000_200.123)
        let record = ReadingProgressRecord(bookID: 2, locatorJSON: "{}", koboSource: "OEBPS/ch1.xhtml", koboSpanID: "kobo.3.1",
                                           progressPercent: 12.5, chapterProgressPercent: 40, chapterTitle: "One",
                                           status: .reading, localUpdatedAt: saved, needsPush: true, lastOpenedAt: saved)
        try store.saveReadingProgress(record)
        let read = try #require(try store.readingProgress(bookID: 2))
        #expect(read.koboSpanID == "kobo.3.1")
        #expect(read.needsPush)
        #expect(try store.readingProgressNeedingPush().map(\.bookID) == [2])

        // A push answer for an older save does not clear a newer change.
        try store.markReadingProgressPushed(bookID: 2, localUpdatedAt: saved.addingTimeInterval(-5), serverTimestamp: nil)
        #expect(try store.readingProgress(bookID: 2)?.needsPush == true)

        let server = Date(timeIntervalSince1970: 1_800_000_300)
        try store.markReadingProgressPushed(bookID: 2, localUpdatedAt: read.localUpdatedAt, serverTimestamp: server)
        let pushed = try #require(try store.readingProgress(bookID: 2))
        #expect(!pushed.needsPush)
        #expect(pushed.serverPriorityTimestamp == server)
        #expect(pushed.serverSyncedAt != nil)
        #expect(try store.readingProgressNeedingPush().isEmpty)
    }

    @Test func progressForUnknownBookIsIgnored() throws {
        try store.saveReadingProgress(ReadingProgressRecord(bookID: 99, progressPercent: 10))
        #expect(try store.readingProgress(bookID: 99) == nil)
    }

    @Test func overviewListsProgressDownloadsAndContinueReading() throws {
        let now = Date(timeIntervalSince1970: 1_800_001_000)
        try store.saveReadingProgress(ReadingProgressRecord(bookID: 1, progressPercent: 30, status: .reading, localUpdatedAt: now,
                                                            lastOpenedAt: now.addingTimeInterval(-60)))
        try store.saveReadingProgress(ReadingProgressRecord(bookID: 2, progressPercent: 70, status: .reading, localUpdatedAt: now,
                                                            needsPush: true, lastOpenedAt: now))
        try store.saveReadingProgress(ReadingProgressRecord(bookID: 3, progressPercent: 99, status: .finished, localUpdatedAt: now,
                                                            lastOpenedAt: now))
        try store.saveDownloadedBook(DownloadedBookRecord(bookID: 2, format: "EPUB", fileName: "Kim.epub", fileSize: 1, downloadedAt: now))
        let overview = try store.readingOverview()
        #expect(overview.progress == [1: 30, 2: 70, 3: 100])
        #expect(overview.finished == [3])
        #expect(overview.downloaded.keys.sorted() == [2])
        #expect(overview.continueReading.map(\.id) == [2, 1], "most recently opened first; finished books are not listed")
        #expect(overview.pendingPushCount == 1)
    }

    @Test func deletedBookTakesItsRowsAlong() throws {
        try store.saveReadingProgress(ReadingProgressRecord(bookID: 1, progressPercent: 30))
        try store.saveDownloadedBook(DownloadedBookRecord(bookID: 1, format: "EPUB", fileName: "Emma.epub", fileSize: 1, downloadedAt: Date()))
        try store.deleteBooks(ids: [1])
        #expect(try store.readingProgress(bookID: 1) == nil)
        #expect(try store.downloadedBook(id: 1) == nil)
    }

    @Test func listingUpdateKeepsProgress() throws {
        try store.saveReadingProgress(ReadingProgressRecord(bookID: 1, progressPercent: 30))
        _ = try store.upsertBooks([
            BookInput(id: 1, uuid: "u1", title: "Emma (revised)", titleSort: "Emma", authors: ["Jane Austen"], authorSort: "Austen, Jane",
                      dateAdded: Date(timeIntervalSince1970: 1_800_000_000)),
        ])
        #expect(try store.readingProgress(bookID: 1)?.progressPercent == 30)
    }

    @Test func signOutEraseRemovesEverything() throws {
        try store.saveReadingProgress(ReadingProgressRecord(bookID: 1, progressPercent: 30))
        try store.saveDownloadedBook(DownloadedBookRecord(bookID: 1, format: "EPUB", fileName: "Emma.epub", fileSize: 1, downloadedAt: Date()))
        try store.eraseAll()
        #expect(try store.downloadedBooks().isEmpty)
        #expect(try store.readingOverview() == .empty)
    }
}
