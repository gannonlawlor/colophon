import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import LibrarySync

@Suite("sync engine")
struct SyncEngineTests {
    let store: LibraryStore
    let remote: StubRemote

    init() throws {
        store = try LibraryStore.inMemory()
        remote = StubRemote(books: StubRemote.library(12))
    }

    func engine(pageSize: Int = 5, concurrency: Int = 3, overlap: Int = 2, now: @escaping @Sendable () -> Date = Date.init) -> SyncEngine {
        var configuration = SyncEngine.Configuration()
        configuration.pageSize = pageSize
        configuration.detailConcurrency = concurrency
        configuration.resumeOverlap = overlap
        configuration.quickPageSize = 3
        configuration.detailsBatchSize = 2
        return SyncEngine(remote: remote, store: store, configuration: configuration, now: now)
    }

    final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _items: [SyncProgress] = []
        var items: [SyncProgress] { lock.withLock { _items } }
        func append(_ progress: SyncProgress) { lock.withLock { _items.append(progress) } }
    }

    @Test func aBrowserSignInEnrichesFromTheBookPagesInsteadOfTheFeeds() async throws {
        remote.feeds = false
        remote.setRating(6, uuid: "uuid-4")
        let report = try await engine().fullSync()

        #expect(report.listed == 12)
        #expect(report.enrichment.opdsBooks == 0)
        #expect(remote.opdsCalls == 0, "OPDS needs HTTP Basic, which a browser sign-in cannot send")
        #expect(remote.detailUUIDs.isEmpty)
        #expect(Set(remote.pageDetailIDs) == Set(1...12))
        #expect(report.enrichment.detailsFetched == 12)
        let four = try #require(try store.bookDetail(id: 4))
        #expect(four.formats.map(\.format) == ["EPUB"], "downloads still know the formats")
        #expect(four.item.rating == 6)
    }

    @Test func fullSyncListsEnrichesAndReportsProgress() async throws {
        remote.books[0].isArchived = true // id 12: not in OPDS
        remote.setRating(8, uuid: "uuid-3")
        let log = ProgressLog()
        let report = try await engine().fullSync(progress: log.append)

        #expect(report.listed == 12)
        #expect(report.inserted == 12)
        #expect(report.deletionApplied)
        #expect(report.enrichment.opdsBooks == 11)
        #expect(report.enrichment.detailsFetched == 12)
        #expect(try store.totalBookCount() == 12)
        #expect(remote.listOffsets == [0, 5, 10])

        let three = try #require(try store.bookDetail(id: 3))
        #expect(three.item.rating == 8)
        #expect(three.formats.map(\.format) == ["EPUB"])
        let archived = try #require(try store.bookDetail(id: 12))
        #expect(archived.formats.count == 1, "archived books get formats from /ajax/book")

        let phases = log.items.map(\.phase)
        #expect(phases.first == .listing)
        #expect(phases.contains(.removingDeleted))
        #expect(phases.last == .details)
        #expect(log.items.last?.completed == 12)
        #expect(try store.syncDate(SyncStateKey.lastFullSync) != nil)
    }

    @Test func secondFullSyncDoesNotRefetchFreshDetails() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        remote.resetCounters()
        let report = try await engine.fullSync()
        #expect(report.inserted == 0)
        #expect(report.updated == 0)
        #expect(remote.detailUUIDs.isEmpty)
        #expect(remote.opdsCalls > 0, "the cheap OPDS pass runs on every full sync")
    }

    @Test func changedListingRefetchesOnlyThatBook() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        remote.resetCounters()
        remote.books[4].title = "Renamed"
        let report = try await engine.fullSync()
        #expect(report.updated == 1)
        #expect(remote.detailUUIDs == [remote.books[4].uuid])
    }

    @Test func detailsOlderThanTheIntervalAreRefreshed() async throws {
        let clock = Clock()
        let engine = engine(now: { clock.now })
        _ = try await engine.fullSync()
        remote.resetCounters()
        clock.now += 31 * 86_400
        _ = try await engine.fullSync()
        #expect(remote.detailUUIDs.count == 12)
    }

    @Test func deletedOnServerIsDeletedLocally() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        remote.books.removeAll { [3, 7].contains($0.id) }
        let report = try await engine.fullSync()
        #expect(report.deleted == 2)
        #expect(try store.existingBookIDs(among: [3, 7, 8]) == [8])
    }

    @Test func interruptedListingDeletesNothingAndResumes() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        remote.books.removeAll { $0.id == 1 }
        remote.failListAtOffset = 10
        remote.resetCounters()
        await #expect(throws: StubRemote.Failure.self) { try await engine.fullSync() }
        #expect(try store.existingBookIDs(among: [1]) == [1], "nothing deleted after an interrupted pass")
        #expect(try await engine.isFullSyncDue())

        remote.failListAtOffset = nil
        remote.resetCounters()
        let report = try await engine.fullSync()
        #expect(remote.listOffsets.first == 8, "resumes at the saved offset minus the overlap")
        #expect(report.deletionApplied)
        #expect(try store.existingBookIDs(among: [1]).isEmpty)
    }

    @Test func incompleteListingSkipsDeletion() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        remote.books.removeAll { $0.id == 2 }
        remote.reportedTotal = 20
        let report = try await engine.fullSync()
        #expect(!report.deletionApplied)
        #expect(try store.existingBookIDs(among: [2]) == [2])
    }

    @Test func interruptedDetailsKeepProgressAndContinueLater() async throws {
        remote.failDetailsAfter = 5
        let engine = engine(concurrency: 1)
        await #expect(throws: StubRemote.Failure.self) { try await engine.fullSync() }
        #expect(try store.totalBookCount() == 12, "listing is committed before enrichment")
        let remaining = try store.booksNeedingDetails(refreshBefore: nil).count
        #expect(remaining == 7)

        remote.failDetailsAfter = nil
        remote.resetCounters()
        let report = try await engine.enrich()
        #expect(report.detailsFetched == 7)
        #expect(remote.detailUUIDs.count == 7)
        #expect(try store.booksNeedingDetails(refreshBefore: nil).isEmpty)
    }

    @Test func cancellationStopsCleanly() async throws {
        remote.detailsDelay = .milliseconds(20)
        let engine = engine(concurrency: 2)
        let task = Task { try await engine.fullSync() }
        try await Task.sleep(for: .milliseconds(60))
        task.cancel()
        _ = await task.result
        // Whatever finished is stored; the rest is still pending; the engine is free again.
        let pending = try store.booksNeedingDetails(refreshBefore: nil).count
        #expect(pending <= 12)
        remote.detailsDelay = .zero
        _ = try await engine.enrich()
        #expect(try store.booksNeedingDetails(refreshBefore: nil).isEmpty)
    }

    @Test func detailConcurrencyIsBounded() async throws {
        remote.detailsDelay = .milliseconds(5)
        _ = try await engine(concurrency: 3).fullSync()
        #expect(remote.maxInFlight <= 3)
        #expect(remote.maxInFlight >= 2)
    }

    @Test func quickSyncStopsAtAKnownBook() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        remote.resetCounters()
        let newBooks = [StubRemote.book(14, daysAgo: -2), StubRemote.book(13, daysAgo: -1)]
        remote.books.insert(contentsOf: newBooks, at: 0)
        let report = try await engine.quickSync()
        #expect(report.newBookIDs == [14, 13])
        #expect(report.reachedKnownBook)
        #expect(remote.listOffsets == [0])
        #expect(Set(remote.detailUUIDs) == ["uuid-14", "uuid-13"])
        #expect(try store.totalBookCount() == 14)
    }

    @Test func quickSyncOnEmptyStoreAsksForFullSync() async throws {
        let report = try await engine().quickSync()
        #expect(report.needsFullSync)
        #expect(remote.listOffsets.isEmpty)
    }

    @Test func quickSyncAsksForFullSyncWhenBooksWereDeletedElsewhere() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        remote.books.remove(at: 4)
        let report = try await engine.quickSync()
        #expect(report.needsFullSync)
        #expect(try store.totalBookCount() == 12, "quick sync itself never deletes")
        let full = try await engine.fullSync()
        #expect(full.deletionApplied)
        #expect(try store.totalBookCount() == 11)

        let again = try await engine.quickSync()
        #expect(!again.needsFullSync)
    }

    @Test func quickSyncPageBudget() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        remote.books.insert(contentsOf: (100...140).reversed().map { StubRemote.book($0, daysAgo: -$0) }, at: 0)
        let report = try await engine.quickSync()
        #expect(!report.reachedKnownBook, "41 new books exceed 10 pages of 3")
        #expect(report.newBookIDs.count == 30)
    }

    @Test func shelvesSync() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        let detective = RemoteShelf(id: 1, kind: .regular, name: "Detective", isPublic: true)
        let magic = RemoteShelf(id: 1, kind: .magic, name: "Recently Added", isPublic: false, icon: "⏰")
        remote.setShelves([
            (detective, [StubRemote.opdsEntry(for: remote.books[0], withID: true), StubRemote.opdsEntry(for: remote.books[1], withID: false)]),
            (magic, []),
        ])
        try await engine.syncShelves()
        let shelves = try store.shelves()
        #expect(shelves.map(\.name) == ["Detective", "Recently Added"])
        #expect(shelves.first?.bookCount == 2, "ids from links and from the uuid map")
        #expect(shelves.last?.kind == .magic)
        #expect(shelves.last?.icon == "⏰")
        #expect(try store.syncDate(SyncStateKey.lastShelvesSync) != nil)
    }

    @Test func oneOperationAtATime() async throws {
        remote.detailsDelay = .milliseconds(20)
        let engine = engine()
        let running = Task { try await engine.fullSync() }
        try await Task.sleep(for: .milliseconds(10))
        await #expect(throws: SyncError.alreadyRunning) { try await engine.quickSync() }
        _ = try await running.value
        _ = try await engine.quickSync()
    }

    @Test func writeThrough() async throws {
        let engine = engine()
        _ = try await engine.fullSync()
        var book = remote.books[2]
        book.title = "Edited Title"
        book.isRead = true
        try engine.apply(changedBook: book)
        let detail = try #require(try store.bookDetail(id: book.id))
        #expect(detail.item.title == "Edited Title")
        #expect(detail.item.isRead)
        #expect(try store.booksNeedingDetails(refreshBefore: nil).map(\.id) == [book.id], "details become stale")

        let form = BookEditForm(bookID: book.id, fields: [], identifiers: [BookIdentifier(type: "ISBN", value: "123")], customColumns: [])
        try engine.apply(editForm: form)
        #expect(try store.bookDetail(id: book.id)?.identifiers.map(\.type) == ["isbn"])

        try engine.applyDeletion(bookIDs: [book.id])
        #expect(try store.bookDetail(id: book.id) == nil)
    }

    @Test func fullSyncDueAfterADay() async throws {
        let clock = Clock()
        let engine = engine(now: { clock.now })
        #expect(try await engine.isFullSyncDue())
        _ = try await engine.fullSync()
        let due = try await engine.isFullSyncDue()
        #expect(!due)
        clock.now += 86_401
        #expect(try await engine.isFullSyncDue())
    }

    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }
}
