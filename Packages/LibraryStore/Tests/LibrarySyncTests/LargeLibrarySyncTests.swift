import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import LibrarySync

/// The large-library changes (release plan 1.4, docs/PERFORMANCE.md): the details pass runs on
/// its own after the cheap passes, the periodic refresh is spread, the pass can pause, and it
/// estimates the time it still needs.
@Suite("large-library sync")
struct LargeLibrarySyncTests {
    let store: LibraryStore
    let remote: StubRemote

    init() throws {
        store = try LibraryStore.inMemory()
        remote = StubRemote(books: StubRemote.library(40))
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { value } }
        func advance(days: Double) { lock.withLock { value = value.addingTimeInterval(days * 86_400) } }
    }

    func engine(clock: Clock? = nil, share: Double = 1.0 / 30, minimum: Int = 5) -> SyncEngine {
        var configuration = SyncEngine.Configuration()
        configuration.pageSize = 10
        configuration.detailConcurrency = 3
        configuration.detailsBatchSize = 4
        configuration.detailsRefreshShare = share
        configuration.detailsRefreshMinimum = minimum
        guard let clock else { return SyncEngine(remote: remote, store: store, configuration: configuration) }
        return SyncEngine(remote: remote, store: store, configuration: configuration, now: { clock.now })
    }

    @Test func cheapPassesMakeNoDetailsRequests() async throws {
        let engine = engine()
        let report = try await engine.fullSync(includeDetails: false)
        #expect(report.listed == 40)
        #expect(report.enrichment.opdsBooks == 40)
        #expect(remote.detailUUIDs.isEmpty, "the per-book requests wait for refreshDetails")
        #expect(try store.booksNeedingDetails(refreshBefore: nil).count == 40)
        #expect(try store.bookDetail(id: 7)?.formats.map(\.format) == ["EPUB"], "formats come from OPDS")

        let details = try await engine.refreshDetails()
        #expect(details.detailsFetched == 40)
        #expect(!details.detailsPaused)
        #expect(try store.booksNeedingDetails(refreshBefore: nil).isEmpty)
    }

    @Test func theOPDSPassKeepsTagsWithCommasWhole() async throws {
        // The listing joins tags with "," so a comma tag arrives split; the feed has it whole.
        remote.books[3].tags = ["Fiction", "Historical", "War"]
        remote.opdsTags[remote.books[3].uuid] = ["Fiction, Historical", "War"]
        let id = remote.books[3].id
        _ = try await engine().fullSync(includeDetails: false)
        let tags = try #require(try store.bookDetail(id: id)).tags.map(\.name)
        #expect(tags == ["Fiction, Historical", "War"], "OPDS categories carry each tag whole: \(tags)")
    }

    @Test func anOPDSEntryWithoutTagsNeverClearsTheListingsTags() throws {
        let entry = OPDSEntry(id: "urn:uuid:x", title: "T", authors: [], published: nil, updated: nil, languages: [],
                              categories: [OPDSCategory(scheme: "custom_column:Mood", term: "Mood", label: "Happy")],
                              summary: nil, links: [])
        let book = try #require(OPDSBookEntry(entry: entry))
        #expect(EnrichmentInput(book, bookID: 1).exactTags == nil)
    }

    @Test func thePeriodicRefreshIsSpreadOverManySyncs() async throws {
        let clock = Clock()
        let engine = engine(clock: clock, share: 0.1, minimum: 1)
        _ = try await engine.fullSync(includeDetails: false)
        _ = try await engine.refreshDetails()
        remote.resetCounters()

        // Nothing is due within the interval.
        clock.advance(days: 29)
        #expect(try await engine.refreshDetails().detailsFetched == 0)

        // A day past the interval the whole library is due, but one sync takes only its share,
        // oldest first, and the next sync the next share.
        clock.advance(days: 2)
        #expect(try store.booksNeedingDetails(refreshBefore: clock.now.addingTimeInterval(-30 * 86_400)).count == 40)
        #expect(try await engine.detailsCandidateCount() == 4)
        let first = try await engine.refreshDetails()
        #expect(first.detailsFetched == 4)
        let firstBatch = Set(remote.detailUUIDs)
        clock.advance(days: 1)
        let second = try await engine.refreshDetails()
        #expect(second.detailsFetched == 4)
        #expect(Set(remote.detailUUIDs).count == 8, "the next share, not the same books again")
        #expect(firstBatch.isSubset(of: Set(remote.detailUUIDs)))
    }

    @Test func missingAndStaleDetailsAreNeverHeldBackByTheBudget() async throws {
        let clock = Clock()
        let engine = engine(clock: clock, share: 0.01, minimum: 1)
        _ = try await engine.fullSync(includeDetails: false)
        #expect(try await engine.detailsCandidateCount() == 40, "a first sync fetches every missing book")
        _ = try await engine.refreshDetails()
        remote.books[5].title = "Changed"
        _ = try await engine.fullSync(includeDetails: false)
        clock.advance(days: 31)
        #expect(try await engine.detailsCandidateCount() == 2, "the changed book plus one due book")
    }

    @Test func thePassPausesWhenAskedAndContinuesNextTime() async throws {
        let engine = engine()
        _ = try await engine.fullSync(includeDetails: false)
        let allowed = Counter(limit: 9)
        let paused = try await engine.refreshDetails(shouldContinue: { allowed.next() })
        #expect(paused.detailsPaused)
        #expect(paused.detailsFetched >= 9 && paused.detailsFetched < 40, "requests in flight finish, nothing new starts")
        let left = try store.booksNeedingDetails(refreshBefore: nil).count
        #expect(left == 40 - paused.detailsFetched, "what was fetched is stored")
        #expect(try store.syncDate(SyncStateKey.lastEnrichment) == nil, "a paused pass is not a finished one")

        let rest = try await engine.enrich()
        #expect(rest.detailsFetched == left)
        #expect(!rest.detailsPaused)
        #expect(try store.booksNeedingDetails(refreshBefore: nil).isEmpty)
    }

    @Test func aPassThatMayNotStartFetchesNothing() async throws {
        let engine = engine()
        _ = try await engine.fullSync(includeDetails: false)
        let report = try await engine.refreshDetails(shouldContinue: { false })
        #expect(report.detailsPaused)
        #expect(report.detailsFetched == 0)
        #expect(remote.detailUUIDs.isEmpty)
    }

    @Test func detailsProgressCarriesATimeEstimate() async throws {
        remote.detailsDelay = .milliseconds(2)
        let log = SyncEngineTests.ProgressLog()
        var configuration = SyncEngine.Configuration()
        configuration.detailsBatchSize = 4
        configuration.detailConcurrency = 2
        let engine = SyncEngine(remote: remote, store: store, configuration: configuration)
        _ = try await engine.fullSync(includeDetails: false)
        _ = try await engine.refreshDetails(progress: log.append)
        let details = log.items.filter { $0.phase == .details }
        #expect(details.first?.estimatedSecondsRemaining == nil, "no rate before anything is fetched")
        #expect(details.last?.completed == 40)
        #expect(details.last?.estimatedSecondsRemaining == 0 || details.last?.estimatedSecondsRemaining == nil)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var left: Int
        init(limit: Int) { left = limit }
        func next() -> Bool { lock.withLock { left -= 1; return left >= 0 } }
    }
}

@Suite("remaining time estimate")
struct RemainingTimeEstimatorTests {
    let start = Date(timeIntervalSince1970: 0)

    @Test func silentUntilTheRateMeansSomething() {
        let estimator = RemainingTimeEstimator(start: start)
        #expect(estimator.secondsRemaining(completed: 5, total: 1000, now: start.addingTimeInterval(60)) == nil, "too few done")
        #expect(estimator.secondsRemaining(completed: 100, total: 1000, now: start.addingTimeInterval(2)) == nil, "too early")
    }

    @Test func extrapolatesTheRateSoFar() throws {
        let estimator = RemainingTimeEstimator(start: start)
        // 100 books in 10 s: 900 left take 90 s.
        let remaining = try #require(estimator.secondsRemaining(completed: 100, total: 1000, now: start.addingTimeInterval(10)))
        #expect(abs(remaining - 90) < 0.001)
        #expect(estimator.secondsRemaining(completed: 1000, total: 1000, now: start.addingTimeInterval(100)) == 0)
    }

    @Test func workDoneBeforeTheRunIsNotTimed() throws {
        let estimator = RemainingTimeEstimator(start: start, alreadyDone: 500)
        // 100 more in 10 s; 400 left take 40 s.
        let remaining = try #require(estimator.secondsRemaining(completed: 600, total: 1000, now: start.addingTimeInterval(10)))
        #expect(abs(remaining - 40) < 0.001)
    }
}
