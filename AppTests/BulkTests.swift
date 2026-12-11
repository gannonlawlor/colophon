import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

@Suite("selection")
@MainActor
struct SelectionTests {
    @Test func selectAllOverALargeQueryHoldsIDsOnly() {
        let store = try! LibraryStore.inMemory()
        let collection = BookCollectionModel(store: store, query: BookQuery())
        collection.apply(Array(1...5000))
        let selection = BookSelection()
        selection.begin()
        let clock = ContinuousClock()
        let elapsed = clock.measure { selection.selectAll(collection.ids) }
        #expect(selection.count == 5000)
        #expect(selection.isAllSelected(collection.ids))
        #expect(elapsed < .milliseconds(200))
        #expect(collection.rows.count <= BookCollectionModel.pageSize * BookCollectionModel.residentPages,
                "no rows were loaded for the selection")
        selection.clear()
        #expect(selection.count == 0)
    }

    @Test func toggleRangeOrderAndRetain() {
        let order = [10, 20, 30, 40, 50, 60]
        let selection = BookSelection()
        selection.begin(with: 20)
        #expect(selection.ids == [20])
        selection.selectRange(to: 50, in: order)
        #expect(selection.ordered(in: order) == [20, 30, 40, 50])
        selection.toggle(30)
        #expect(selection.ordered(in: order) == [20, 40, 50])
        selection.toggle(10)
        selection.selectRange(to: 30, in: order)
        #expect(selection.ordered(in: order) == [10, 20, 30, 40, 50], "range from the last toggled book")
        selection.retain(only: [10, 40, 60])
        #expect(selection.ordered(in: [60, 40, 10]) == [40, 10], "list order, not selection order")
        selection.end()
        #expect(!selection.isActive)
        #expect(selection.count == 0)
    }
}

@Suite("bulk job center")
@MainActor
struct BulkJobCenterTests {
    func journal() -> BulkJobJournal {
        BulkJobJournal(directory: FileManager.default.temporaryDirectory.appendingPathComponent("center-\(UUID().uuidString)"))
    }

    @Test func runsReportsAndRetriesOnlyFailures() async throws {
        let attempts = Attempts()
        let center = BulkJobCenter(journal: journal()) { _ in
            { id, _ in
                await attempts.add(id)
                if id == 2, await attempts.count(of: 2) == 1 { return .failed("Timed out") }
                if id == 3 { return .refused("Comma tag") }
                return .succeeded
            }
        }
        center.start(.addTags(["X"]), bookIDs: [1, 2, 3], titles: [1: "One", 2: "Two", 3: "Three"])
        #expect(center.isRunning)
        await waitUntil { !center.isRunning }
        let record = try #require(center.presented)
        #expect(record.state == .finished)
        #expect(record.summary == "1 changed · 1 refused · 1 failed")

        center.retryFailed(record)
        await waitUntil { !center.isRunning }
        let retry = try #require(center.presented)
        #expect(retry.bookIDs == [2], "refused books are not retried")
        #expect(retry.succeeded == [2])
        #expect(await attempts.count(of: 3) == 1)
    }

    @Test func aJobFinishedOutOfSightIsReportedLater() async throws {
        let center = BulkJobCenter(journal: journal()) { _ in { _, _ in .succeeded } }
        center.start(.setRead(true), bookIDs: [1, 2], titles: [:])
        center.presented = nil // the sheet was closed
        await waitUntil { !center.isRunning }
        #expect(center.unseen.count == 1)
        center.showPendingReport()
        let shown = try #require(center.presented)
        center.acknowledge(shown)
        #expect(center.unseen.isEmpty)
        #expect(center.presented == nil)
    }

    @Test func aJobInterruptedByAKillIsReportedAtLaunch() throws {
        let journal = journal()
        var record = BulkJobRecord(action: .addTags(["X"]), bookIDs: [1, 2, 3])
        record.outcomes = [1: .succeeded]
        try journal.save(record)
        let center = BulkJobCenter(journal: journal) { _ in { _, _ in .succeeded } }
        center.loadJournal()
        #expect(center.unseen.first?.state == .interrupted)
        #expect(center.unseen.first?.notAttempted == [2, 3])
    }

    /// Sign-out forgets the journal: its records name books and the tags or shelves chosen.
    @Test func signOutErasesTheJournalEvenWhileAJobFinishes() async throws {
        let journal = journal()
        try journal.save(BulkJobRecord(action: .addTags(["Gothic"]), bookIDs: [7], titles: [7: "Dracula"]))
        let center = BulkJobCenter(journal: journal) { _ in
            { _, _ in try? await Task.sleep(for: .milliseconds(50)); return .succeeded }
        }
        center.loadJournal()
        center.start(.addToShelf(serverID: 1, name: "Favourites"), bookIDs: [1, 2], titles: [1: "Emma", 2: "Persuasion"])
        center.eraseJournal()
        #expect(center.unseen.isEmpty)
        await waitUntil { !center.isRunning }
        await waitUntil { journal.loadAll(markingRunningAsInterrupted: false).isEmpty && center.unseen.isEmpty && center.presented == nil }
        #expect(journal.loadAll(markingRunningAsInterrupted: false).isEmpty)
        #expect(center.unseen.isEmpty)
        #expect(center.presented == nil)
    }
}

private actor Attempts {
    var ids: [Int] = []
    func add(_ id: Int) { ids.append(id) }
    func count(of id: Int) -> Int { ids.filter { $0 == id }.count }
}
