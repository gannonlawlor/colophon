import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import LibrarySync

/// Thread-safe recorder for concurrent operations.
private final class Probe: @unchecked Sendable {
    let lock = NSLock()
    var started: [Int] = []
    var running = 0
    var maxRunning = 0
    var finished = 0
    /// For each book, how many books had finished when it started.
    var finishedBeforeStart: [Int: Int] = [:]

    func begin(_ id: Int) {
        lock.withLock {
            started.append(id)
            finishedBeforeStart[id] = finished
            running += 1
            maxRunning = max(maxRunning, running)
        }
    }

    func end() {
        lock.withLock {
            running -= 1
            finished += 1
        }
    }

    var runningNow: Int { lock.withLock { running } }

    /// Waits (up to two seconds) until `count` operations run at once.
    func waitUntilRunning(_ count: Int) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while runningNow < count, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
}

@Suite("bulk job runner")
struct BulkJobRunnerTests {
    func tempJournal() -> BulkJobJournal {
        BulkJobJournal(directory: FileManager.default.temporaryDirectory.appendingPathComponent("bulk-\(UUID().uuidString)"))
    }

    @Test func runsInOrderWithBoundedConcurrencyAndContinuesPastFailures() async {
        let probe = Probe()
        let runner = BulkJobRunner(journal: tempJournal())
        let record = BulkJobRecord(action: .addTags(["X"]), bookIDs: Array(1...9))
        let result = await runner.run(record, concurrency: 3) { id, position in
            probe.begin(id)
            #expect(position == id - 1, "each book is handed out with its selection position")
            // The first three wait for each other, so three run at once whatever the scheduling.
            if id <= 3 { await probe.waitUntilRunning(3) }
            try? await Task.sleep(for: .milliseconds(10))
            probe.end()
            switch id {
            case 4: return .failed("Server error")
            case 6: return .refused("Comma tag")
            case 7: return .unchanged
            default: return .succeeded
            }
        }
        // Books are handed out in selection order, at most three at a time. Books handed out
        // together run concurrently, so the order in which their tasks begin is up to the
        // scheduler (seen: [2, 1, 3, ...]); what holds is that book n starts only once n - 3
        // books have finished.
        #expect(probe.started.sorted() == Array(1...9), "every book attempted once")
        for id in 4...9 {
            #expect((probe.finishedBeforeStart[id] ?? -1) >= id - 3, "book \(id) waited for a free slot")
        }
        #expect(probe.maxRunning == 3)
        #expect(result.state == .finished)
        #expect(result.succeeded == [1, 2, 3, 5, 8, 9])
        #expect(result.failed.map(\.0) == [4])
        #expect(result.refused.map(\.1) == ["Comma tag"])
        #expect(result.summary == "6 changed · 1 already set · 1 refused · 1 failed")
    }

    @Test func cancellingStopsNewBooksAndLetsRunningOnesFinish() async {
        let runner = BulkJobRunner(journal: nil)
        let record = BulkJobRecord(action: .setRead(true), bookIDs: Array(1...10))
        let result = await runner.run(record, concurrency: 2) { id, _ in
            if id == 3 { await runner.cancel(record.id) }
            try? await Task.sleep(for: .milliseconds(5))
            return .succeeded
        }
        #expect(result.state == .cancelled)
        #expect(result.completed >= 3 && result.completed <= 4, "the running books finished: \(result.completed)")
        #expect(result.notAttempted.count == 10 - result.completed)
        #expect(result.summary.hasSuffix("not done"))
    }

    @Test func journalSurvivesAKillAndResumesOnlyTheRest() async throws {
        let journal = tempJournal()
        // A job the app was killed in: journaled after 2 of 4 books.
        var record = BulkJobRecord(action: .addTags(["X"]), bookIDs: [1, 2, 3, 4])
        record.outcomes = [1: .succeeded, 2: .failed("Timeout")]
        try journal.save(record)

        let found = journal.loadAll()
        #expect(found.count == 1)
        #expect(found[0].state == .interrupted)
        #expect(found[0].notAttempted == [3, 4])
        #expect(journal.loadAll().first?.state == .interrupted, "stays interrupted")

        let probe = Probe()
        let runner = BulkJobRunner(journal: journal)
        let resumed = await runner.run(found[0], concurrency: 2) { id, position in
            probe.begin(id)
            probe.end()
            #expect(position == id - 1)
            return .succeeded
        }
        #expect(probe.started.sorted() == [3, 4], "completed books are not redone")
        #expect(resumed.state == .finished)
        #expect(resumed.outcomes[2] == .failed("Timeout"))
        #expect(journal.loadAll().first?.state == .finished)
    }

    @Test func pruneKeepsRecentAcknowledgedJobs() throws {
        let journal = tempJournal()
        for index in 0..<5 {
            var record = BulkJobRecord(action: .setRead(true), bookIDs: [1], startedAt: Date(timeIntervalSince1970: Double(index)))
            record.state = .finished
            record.acknowledged = index != 0
            try journal.save(record)
        }
        journal.prune(keeping: 2)
        let left = journal.loadAll()
        #expect(left.count == 3, "two acknowledged plus the unacknowledged one")
    }
}

@Suite("bulk metadata edits")
struct BulkEditTests {
    let server: FakeEditingServer
    let store: LibraryStore
    let editor: BookEditor

    init() throws {
        server = FakeEditingServer(books: [FakeEditingServer.gatsby(), FakeEditingServer.hound()])
        store = try LibraryStore.inMemory()
        try store.upsertBooks([server.listing(server.book(25)), server.listing(server.book(10))].map(BookInput.init))
        editor = BookEditor(remote: server, store: store)
    }

    @Test func actionsApplyToMetadata() {
        let base = BookSnapshot(listing: server.listing(FakeEditingServer.gatsby()), details: nil, form: nil).metadata
        #expect(BulkAction.addTags(["classics", "Gothic"]).edited(base, position: 0)?.tags == ["American Literature", "Classics", "Jazz Age", "Gothic"])
        #expect(BulkAction.removeTags(["jazz age"]).edited(base, position: 0)?.tags == ["American Literature", "Classics"])
        let numbered = BulkAction.setSeries("Jazz", numberFrom: 1).edited(base, position: 2)
        #expect(numbered?.series == "Jazz")
        #expect(numbered?.seriesIndex == 3)
        #expect(BulkAction.setAuthor("Anon").edited(base, position: 0)?.authors == ["Anon"])
        #expect(BulkAction.setRead(true).edited(base, position: 0) == nil)
    }

    @Test func addsATagThroughThePipeline() async {
        let outcome = await editor.bulkEdit(.addTags(["Gothic"]), bookID: 25, position: 0, titleHints: ["The Great Gatsby"])
        #expect(outcome == .succeeded)
        #expect(server.book(25).tags.contains("Gothic"))
        let again = await editor.bulkEdit(.addTags(["Gothic"]), bookID: 25, position: 0, titleHints: ["The Great Gatsby"])
        #expect(again == .unchanged, "nothing sent when the book already has it")
    }

    @Test func aCommaAuthorIsSetAsOneAuthor() async {
        let outcome = await editor.bulkEdit(.setAuthor("Du Bois, W. E. B."), bookID: 25, position: 0, titleHints: ["The Great Gatsby"])
        #expect(outcome == .succeeded)
        #expect(server.book(25).authors == ["Du Bois, W. E. B."])
        #expect(server.book(25).authorSort == "Du Bois, W. E. B.")
        let again = await editor.bulkEdit(.setAuthor("Du Bois, W. E. B."), bookID: 25, position: 0, titleHints: ["The Great Gatsby"])
        #expect(again == .unchanged, "the listed stored form \"Du Bois| W. E. B.\" reads back as the same author")
    }

    @Test func aCommaTagIsRefusedNotSent() async {
        let writes = server.writes.count
        let outcome = await editor.bulkEdit(.addTags(["Gothic"]), bookID: 10, position: 0, titleHints: ["The Hound of the Baskervilles"])
        guard case .refused(let reason) = outcome else {
            Issue.record("expected a refusal, got \(outcome)")
            return
        }
        #expect(reason.contains("comma"))
        #expect(server.writes.count == writes, "nothing written")
        #expect(server.book(10).tags == ["Classics", "Holmes, Sherlock", "Mystery"])
    }

    @Test func aRenameIsRefused() async {
        let outcome = await editor.bulkEdit(.addTags(["jazz age"]), bookID: 10, position: 0, titleHints: [])
        // "jazz age" differs only in case from the existing tag "Jazz Age" (on Gatsby): the server would rename it everywhere.
        if case .refused = outcome {} else { Issue.record("a case-only rename must be refused: \(outcome)") }
    }

    @Test func aSessionThatEndedMidJobFailsThatBookOnlyAndTheJobGoesOn() async throws {
        server.failures["publishers"] = .sessionRenewed
        let runner = BulkJobRunner(journal: nil)
        let record = BulkJobRecord(action: .setPublisher("Penguin"), bookIDs: [25, 10])
        let result = await runner.run(record, concurrency: 1, gate: {}) { bookID, position in
            await editor.bulkEdit(.setPublisher("Penguin"), bookID: bookID, position: position, titleHints: [])
        }
        #expect(server.writes.filter { $0 == "publishers" }.count == 2, "one attempt per book, none replayed")
        #expect(server.book(10).publisher == "Penguin")
        #expect(server.book(25).publisher != "Penguin")
        #expect(result.outcomes[25].map { if case .failed(let m) = $0 { m.contains("wasn’t sent") } else { false } } == true)
        #expect(result.outcomes[10] == .succeeded)
    }

    @Test func aServerFailureIsReportedWithItsMessage() async {
        server.failures["publishers"] = .rejected("Database is locked")
        let outcome = await editor.bulkEdit(.setPublisher("Penguin"), bookID: 25, position: 0, titleHints: [])
        guard case .failed(let message) = outcome else {
            Issue.record("expected a failure, got \(outcome)")
            return
        }
        #expect(message.contains("Database is locked"))
    }
}

@Suite("bulk job pause")
struct BulkJobGateTests {
    /// While the gate holds (server unavailable) no book starts; when it opens the job goes on.
    @Test func aJobPausesAtTheGateAndResumes() async throws {
        let open = GateBox()
        let started = GateBox()
        let runner = BulkJobRunner(journal: nil)
        let record = BulkJobRecord(action: .addTags(["X"]), bookIDs: [1, 2, 3])
        let task = Task {
            await runner.run(record, concurrency: 1, gate: { while !open.isSet { try? await Task.sleep(for: .milliseconds(2)) } }) { _, _ in
                started.count += 1
                return .succeeded
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(started.count == 0, "paused before the first book")
        open.isSet = true
        let result = await task.value
        #expect(started.count == 3)
        #expect(result.state == .finished)
    }

    @Test func cancellingWhilePausedStartsNothingMore() async throws {
        let open = GateBox()
        let started = GateBox()
        let runner = BulkJobRunner(journal: nil)
        let record = BulkJobRecord(action: .addTags(["X"]), bookIDs: [1, 2, 3])
        let task = Task {
            await runner.run(record, concurrency: 1, gate: { while !open.isSet { try? await Task.sleep(for: .milliseconds(2)) } }) { _, _ in
                started.count += 1
                return .succeeded
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        await runner.cancel(record.id)
        open.isSet = true
        let result = await task.value
        #expect(started.count == 0)
        #expect(result.state == .cancelled)
        #expect(result.notAttempted == [1, 2, 3], "resumable later")
    }
}

private final class GateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _set = false
    private var _count = 0
    var isSet: Bool {
        get { lock.withLock { _set } }
        set { lock.withLock { _set = newValue } }
    }
    var count: Int {
        get { lock.withLock { _count } }
        set { lock.withLock { _count = newValue } }
    }
}

@Suite("bulk action log names")
struct BulkActionLogNameTests {
    /// Logged public: a case name only, never the tags, names or shelves the user chose.
    @Test func logNamesCarryNoLibraryText() {
        let secret = "Gothic Romance"
        let actions: [BulkAction] = [
            .addTags([secret]), .removeTags([secret]), .setSeries(secret, numberFrom: 1), .setAuthor(secret),
            .setPublisher(secret), .setLanguage(secret), .addToShelf(serverID: 3, name: secret),
            .removeFromShelf(serverID: 3, name: secret), .setRead(true), .setArchived(false), .sendToEReader,
        ]
        for action in actions {
            #expect(action.title.contains(secret) || !action.isMetadata)
            #expect(!action.logName.contains(secret))
            #expect(action.logName.allSatisfy { $0.isLetter })
        }
    }
}
