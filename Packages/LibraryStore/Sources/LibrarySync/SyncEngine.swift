import CWAClient
import Foundation
import LibraryStore
import os

/// Keeps the local index in step with the server. CWA has no change feed, so:
///
/// - **Full sync** pages through `/ajax/listbooks`, upserts every row stamped with a new
///   generation, deletes books the pass did not see, then enriches (`enrich`).
/// - **Enrichment** runs an OPDS pass (formats, sizes, publication dates and exact tags for every
///   non-archived book, cheap) and then fetches `/ajax/book/<uuid>` only for books whose details
///   are missing, whose listing changed since (fingerprint), or that are older than
///   `detailsRefreshInterval` (at most `detailsRefreshShare` of the library per full sync, so the
///   refresh never falls due all at once). Progress is committed in small batches, so it is
///   incremental across launches. The details pass is one request per book: on a large library
///   the app runs it last (`fullSync(includeDetails: false)`, shelves, then `refreshDetails`).
/// - **Quick sync** reads the newest pages until it meets a book it already had.
/// - **Shelves sync** replaces shelves and regular-shelf membership from OPDS.
///
/// Every operation commits as it goes and is safe to cancel or kill at any point: an
/// interrupted listing pass resumes from its saved offset (with an overlap) and never deletes
/// anything; enrichment simply picks up the books still needing it.
///
/// One operation runs at a time; a second one throws `SyncError.alreadyRunning`.
/// Write-through methods (`apply…`) may run at any time.
public actor SyncEngine {
    public struct Configuration: Sendable {
        /// listbooks page size (API_NOTES §4.1 recommends 500).
        public var pageSize = 500
        /// Parallel `/ajax/book` requests (each costs the server one password hash, ~50 ms). CWA
        /// answers them one at a time: on a 20,000-book server 1, 2 and 4 in flight all gave about
        /// 20 a second, while another user's page took 34, 71 and 168 ms (docs/PERFORMANCE.md).
        /// Two hide some network latency on a remote server without crowding out other users.
        public var detailConcurrency = 2
        /// Details older than this are refetched during a full sync.
        public var detailsRefreshInterval: TimeInterval = 30 * 86_400
        /// The share of the library whose due details one full sync refreshes (at least
        /// `detailsRefreshMinimum` books). With a daily full sync, 1/30 refreshes every book about
        /// once in `detailsRefreshInterval` without a library-wide refresh on one day.
        public var detailsRefreshShare: Double = 1.0 / 30
        public var detailsRefreshMinimum = 100
        /// Rows re-read before a resumed listing offset, to cover deletions that shifted pages.
        public var resumeOverlap = 50
        /// Quick sync page size and page budget.
        public var quickPageSize = 50
        public var quickMaxPages = 10
        /// Results applied to the store per transaction during the details pass.
        public var detailsBatchSize = 20
        /// A full sync is due when the last one is older than this.
        public var fullSyncInterval: TimeInterval = 86_400

        public init() {}
    }

    private let remote: any LibraryRemote
    private let store: LibraryStore
    private let configuration: Configuration
    private let now: @Sendable () -> Date
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "SyncEngine")
    private var isRunning = false

    public init(remote: any LibraryRemote, store: LibraryStore, configuration: Configuration = Configuration(),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.remote = remote
        self.store = store
        self.configuration = configuration
        self.now = now
    }

    // MARK: - Scheduling helpers

    /// True when no full sync has completed, one was interrupted, or the last one is older than
    /// `fullSyncInterval`.
    public func isFullSyncDue() throws -> Bool {
        if try store.syncValue(SyncStateKey.resumeGeneration) != nil { return true }
        guard let last = try store.syncDate(SyncStateKey.lastFullSync) else { return true }
        return now().timeIntervalSince(last) > configuration.fullSyncInterval
    }

    // MARK: - Full sync

    /// Listing pass, delete detection, then enrichment. Progress is reported per page / batch.
    /// - Parameter includeDetails: `false` stops after the cheap passes (listing, OPDS); the
    ///   caller then runs `refreshDetails`, typically after shelves, so a large library's
    ///   one-request-per-book details pass does not hold everything else back.
    public func fullSync(includeDetails: Bool = true,
                         progress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) async throws -> FullSyncReport {
        try begin()
        defer { end() }
        var report = try await listingPass(progress: progress)
        await recordAccountLocale()
        report.enrichment = try await enrichmentPasses(fullRefresh: true, includeDetails: includeDetails, progress: progress)
        return report
    }

    /// The details pass on its own, as after `fullSync(includeDetails: false)`: missing and stale
    /// details, plus this sync's share of the periodic refresh. `shouldContinue` is asked before
    /// each request; when it says no the pass stops early (`EnrichmentReport.detailsPaused`) with
    /// everything fetched so far stored, and the next run picks up the rest.
    public func refreshDetails(shouldContinue: @escaping @Sendable () -> Bool = { true },
                               progress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) async throws -> EnrichmentReport {
        try begin()
        defer { end() }
        var report = EnrichmentReport()
        try await runDetails(refs: try refreshCandidates(), into: &report, shouldContinue: shouldContinue, progress: progress)
        return report
    }

    /// How many books `refreshDetails` would fetch now (missing, stale and this sync's share of due ones).
    public func detailsCandidateCount() throws -> Int {
        try refreshCandidates().count
    }

    /// Missing and stale details, then the oldest due ones within this sync's refresh budget.
    private func refreshCandidates() throws -> [BookReference] {
        let total = try store.totalBookCount()
        let budget = max(configuration.detailsRefreshMinimum, Int((Double(total) * configuration.detailsRefreshShare).rounded(.up)))
        return try store.booksNeedingDetails(refreshBefore: now().addingTimeInterval(-configuration.detailsRefreshInterval),
                                             refreshLimit: budget)
    }

    /// A second, independent answer that the library is empty: the OPDS "new" feed (a different
    /// route and parser) has no entries. Without feeds there is no second answer, so no.
    private func confirmEmptyLibrary() async -> Bool {
        guard remote.supportsFeeds else { return false }
        do {
            let page = try await remote.fetchOPDSPage(offset: 0)
            return page.entryCount == 0
        } catch {
            return false
        }
    }

    /// Remembers the account's locale; the language names just listed are in it. A failure only
    /// leaves the previous value (language writes are checked with the server either way).
    private func recordAccountLocale() async {
        do {
            if let locale = try await remote.fetchAccountLocale() {
                try store.setSyncValue(locale, for: SyncStateKey.accountLocale)
            }
        } catch {
            logger.warning("Could not read the account's locale: \(error)")
        }
    }

    /// Only the enrichment passes (e.g. to finish an interrupted enrichment on launch).
    public func enrich(shouldContinue: @escaping @Sendable () -> Bool = { true },
                       progress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) async throws -> EnrichmentReport {
        try begin()
        defer { end() }
        return try await enrichmentPasses(fullRefresh: false, includeDetails: true, shouldContinue: shouldContinue, progress: progress)
    }

    private func listingPass(progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> FullSyncReport {
        var report = FullSyncReport()
        let generation: Int64
        var offset: Int
        if let saved = try store.syncValue(SyncStateKey.resumeGeneration).flatMap(Int64.init),
           saved == (try store.currentGeneration()) {
            generation = saved
            let savedOffset = try store.syncValue(SyncStateKey.resumeOffset).flatMap(Int.init) ?? 0
            offset = max(0, savedOffset - configuration.resumeOverlap)
            logger.info("Resuming full sync at offset \(offset)")
        } else {
            generation = try store.beginGeneration()
            offset = 0
            try store.setSyncValue(String(generation), for: SyncStateKey.resumeGeneration)
            try store.setSyncValue("0", for: SyncStateKey.resumeOffset)
        }

        var serverTotal = 0
        progress(SyncProgress(phase: .listing, completed: offset, total: nil))
        while true {
            try Task.checkCancellation()
            let page = try await remote.fetchListPage(offset: offset, limit: configuration.pageSize)
            serverTotal = page.total
            if page.books.isEmpty { break }
            let result = try store.upsertBooks(page.books.map(BookInput.init), generation: generation)
            report.inserted += result.inserted
            report.updated += result.updated
            report.listed += page.books.count
            offset += page.books.count
            try store.setSyncValue(String(offset), for: SyncStateKey.resumeOffset)
            progress(SyncProgress(phase: .listing, completed: min(offset, page.total), total: page.total))
            if offset >= page.total { break }
        }

        progress(SyncProgress(phase: .removingDeleted, completed: 0, total: nil))
        let seen = try store.seenBookCount(generation: generation)
        let stored = try store.totalBookCount()
        let emptyConfirmed = seen == 0 && stored > 0 ? await confirmEmptyLibrary() : true
        if !emptyConfirmed {
            // A listing that reads as empty while books are stored is more likely a broken answer
            // than a library emptied on the server: never delete everything on its word alone.
            logger.warning("Listing reported no books but \(stored) are stored; not deleting any")
        } else if seen >= serverTotal {
            report.deleted = try store.deleteBooks(notSeenIn: generation)
            report.deletionApplied = true
        } else {
            logger.warning("Listing saw \(seen) of \(serverTotal) books; skipping deletion until the next full sync")
        }
        try store.setSyncValue(nil, for: SyncStateKey.resumeGeneration)
        try store.setSyncValue(nil, for: SyncStateKey.resumeOffset)
        try store.setSyncDate(now(), for: SyncStateKey.lastFullSync)
        logger.info("Listing pass: \(report.listed) listed, \(report.inserted) new, \(report.updated) changed, \(report.deleted) deleted")
        return report
    }

    // MARK: - Enrichment

    private func enrichmentPasses(fullRefresh: Bool, includeDetails: Bool, shouldContinue: @escaping @Sendable () -> Bool = { true },
                                  progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> EnrichmentReport {
        var report = EnrichmentReport()
        // A browser sign-in has no password for the OPDS feeds (HTTP Basic): the formats and
        // sizes come from the details pass alone, which then reads the books' HTML pages.
        let opdsPending = try store.syncValue(SyncStateKey.opdsResumeOffset) != nil
        if remote.supportsFeeds, fullRefresh || opdsPending {
            do {
                report.opdsBooks = try await opdsPass(progress: progress)
            } catch where !remote.supportsFeeds {
                // The server just refused this sign-in on the feeds: the details pass covers them.
                try store.setSyncValue(nil, for: SyncStateKey.opdsResumeOffset)
            }
        }
        guard includeDetails else { return report }
        let refs = fullRefresh ? try refreshCandidates() : try store.booksNeedingDetails(refreshBefore: nil)
        try await runDetails(refs: refs, into: &report, shouldContinue: shouldContinue, progress: progress)
        return report
    }

    private func runDetails(refs: [BookReference], into report: inout EnrichmentReport,
                            shouldContinue: @escaping @Sendable () -> Bool,
                            progress: @escaping @Sendable (SyncProgress) -> Void) async throws {
        let details = try await detailsPass(refs, shouldContinue: shouldContinue, progress: progress)
        report.detailsFetched = details.fetched
        report.detailsMissing = details.missing
        report.detailsPaused = details.paused
        if !details.paused { try store.setSyncDate(now(), for: SyncStateKey.lastEnrichment) }
    }

    private func opdsPass(progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> Int {
        let total = try store.totalBookCount()
        var offset = try store.syncValue(SyncStateKey.opdsResumeOffset).flatMap(Int.init) ?? 0
        try store.setSyncValue(String(offset), for: SyncStateKey.opdsResumeOffset)
        let idsByUUID = try store.bookIDsByUUID()
        var applied = 0
        progress(SyncProgress(phase: .formats, completed: offset, total: total))
        while true {
            try Task.checkCancellation()
            let page = try await remote.fetchOPDSPage(offset: offset)
            if page.entryCount == 0 { break }
            let inputs = page.books.compactMap { entry -> EnrichmentInput? in
                guard let id = entry.bookID ?? idsByUUID[entry.uuid] else { return nil }
                return EnrichmentInput(entry, bookID: id)
            }
            try store.applyEnrichment(inputs, at: now())
            applied += inputs.count
            offset += page.entryCount
            try store.setSyncValue(String(offset), for: SyncStateKey.opdsResumeOffset)
            progress(SyncProgress(phase: .formats, completed: min(offset, total), total: total))
        }
        try store.setSyncValue(nil, for: SyncStateKey.opdsResumeOffset)
        return applied
    }

    private func detailsPass(_ refs: [BookReference], shouldContinue: @escaping @Sendable () -> Bool = { true },
                             progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> (fetched: Int, missing: Int, paused: Bool) {
        guard !refs.isEmpty else { return (0, 0, false) }
        let remote = self.remote
        let detailsRoute = remote.supportsDetailsRoute
        let fetch: @Sendable (BookReference) async throws -> RemoteBookDetails? = { ref in
            detailsRoute ? try await remote.fetchDetails(uuid: ref.uuid) : try await remote.fetchPageDetails(bookID: ref.id)
        }
        let concurrency = max(1, configuration.detailConcurrency)
        let batchSize = max(1, configuration.detailsBatchSize)
        let stamp = now()
        var tally = DetailsTally()
        let estimator = RemainingTimeEstimator(start: Date())
        var paused = false
        let total = refs.count
        let report: @Sendable (Int) -> Void = { completed in
            progress(SyncProgress(phase: .details, completed: completed, total: total,
                                  estimatedSecondsRemaining: estimator.secondsRemaining(completed: completed, total: total, now: Date())))
        }

        progress(SyncProgress(phase: .details, completed: 0, total: refs.count))
        do {
            try await withThrowingTaskGroup(of: (BookReference, RemoteBookDetails?).self) { group in
                var pending = refs.makeIterator()
                for _ in 0..<concurrency {
                    guard shouldContinue(), let ref = pending.next() else { break }
                    group.addTask { (ref, try await fetch(ref)) }
                }
                while let (ref, details) = try await group.next() {
                    try tally.record(ref, details, store: store, stamp: stamp)
                    if tally.buffer.count >= batchSize {
                        try tally.flush(store: store, stamp: stamp)
                        report(tally.completed)
                    }
                    guard !paused else { continue }
                    if !shouldContinue() {
                        // Let the requests in flight finish; ask for nothing more.
                        paused = true
                    } else if let next = pending.next() {
                        group.addTask { (next, try await fetch(next)) }
                    }
                }
            }
        } catch {
            // Keep what was fetched before the failure or cancellation.
            try? tally.flush(store: store, stamp: stamp)
            throw error
        }
        try tally.flush(store: store, stamp: stamp)
        paused = paused || (tally.completed < refs.count)
        report(tally.completed)
        if paused { logger.info("Details pass paused after \(tally.completed) of \(refs.count)") }
        return (tally.fetched, tally.missing, paused)
    }

    /// Accumulates details results and applies them in batches.
    private struct DetailsTally {
        var buffer: [EnrichmentInput] = []
        var fetched = 0
        var missing = 0
        var completed = 0

        mutating func record(_ ref: BookReference, _ details: RemoteBookDetails?, store: LibraryStore, stamp: Date) throws {
            completed += 1
            if let details, details.id == ref.id {
                buffer.append(EnrichmentInput(details))
                fetched += 1
            } else {
                try store.markDetailsUnavailable(bookID: ref.id, at: stamp)
                missing += 1
            }
        }

        mutating func flush(store: LibraryStore, stamp: Date) throws {
            guard !buffer.isEmpty else { return }
            try store.applyEnrichment(buffer, at: stamp)
            buffer.removeAll()
        }
    }

    // MARK: - Quick sync

    /// Reads the newest pages until a page contains a book that was already stored, upserts
    /// them, and fetches details for the new books. Returns `needsFullSync` on an empty store and
    /// when the server lists fewer books than are stored (deleted elsewhere).
    public func quickSync() async throws -> QuickSyncReport {
        try begin()
        defer { end() }
        var report = QuickSyncReport()
        guard try store.totalBookCount() > 0 else {
            report.needsFullSync = true
            return report
        }
        var offset = 0
        var newIDs: [Int] = []
        var serverTotal: Int?
        report.reachedKnownBook = false
        for _ in 0..<configuration.quickMaxPages {
            try Task.checkCancellation()
            let page = try await remote.fetchListPage(offset: offset, limit: configuration.quickPageSize)
            serverTotal = page.total
            if page.books.isEmpty {
                report.reachedKnownBook = true
                break
            }
            let known = try store.existingBookIDs(among: page.books.map(\.id))
            newIDs += page.books.map(\.id).filter { !known.contains($0) }
            try store.upsertBooks(page.books.map(BookInput.init))
            offset += page.books.count
            if !known.isEmpty || offset >= page.total {
                report.reachedKnownBook = true
                break
            }
        }
        report.newBookIDs = newIDs
        // Quick sync never deletes. If the server now lists fewer books than are stored, some
        // were deleted elsewhere: ask for a full sync, whose complete pass removes them safely.
        if let serverTotal, try store.totalBookCount() > serverTotal {
            report.needsFullSync = true
        }
        if !newIDs.isEmpty {
            let refs = try store.booksNeedingDetails(refreshBefore: nil).filter { newIDs.contains($0.id) }
            _ = try await detailsPass(refs, progress: { _ in })
        }
        try store.setSyncDate(now(), for: SyncStateKey.lastQuickSync)
        return report
    }

    // MARK: - Shelves

    /// Replaces shelves and regular-shelf membership. Magic-shelf contents are not synced
    /// (they are rule-based and can be large); fetch them on demand.
    public func syncShelves(progress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) async throws {
        try begin()
        defer { end() }
        let shelves = try await remote.fetchShelves()
        let idsByUUID = try store.bookIDsByUUID()
        var inputs: [ShelfInput] = []
        progress(SyncProgress(phase: .shelves, completed: 0, total: shelves.count))
        for (index, shelf) in shelves.enumerated() {
            try Task.checkCancellation()
            var bookIDs: [Int]?
            if shelf.kind == .regular {
                bookIDs = try await remote.fetchShelfBooks(shelf).compactMap { $0.bookID ?? idsByUUID[$0.uuid] }
            }
            inputs.append(ShelfInput(serverID: shelf.id, kind: ShelfKind(shelf.kind), name: shelf.name,
                                     isPublic: shelf.isPublic, icon: shelf.icon, bookIDs: bookIDs))
            progress(SyncProgress(phase: .shelves, completed: index + 1, total: shelves.count))
        }
        try store.replaceShelves(inputs)
        try store.setSyncDate(now(), for: SyncStateKey.lastShelvesSync)
    }

    // MARK: - Write-through (Phase 3 edits)

    /// Stores a book the app just changed on the server (a fresh listing row), without waiting
    /// for a sync. Its details become stale and are refetched by the next enrichment.
    public nonisolated func apply(changedBook book: RemoteBook) throws {
        try store.upsertBooks([BookInput(book)])
    }

    /// Stores fresh `/ajax/book` details for a book.
    public nonisolated func apply(details: RemoteBookDetails) throws {
        try store.applyEnrichment([EnrichmentInput(details)])
    }

    /// Stores identifiers read from a book's edit form.
    public nonisolated func apply(editForm: BookEditForm) throws {
        try store.setIdentifiers(editForm.identifiers.map { (type: $0.type, value: $0.value) }, bookID: editForm.bookID)
        try store.replaceCustomColumnDefinitions(editForm.customColumns.map(CustomColumnSchema.init))
    }

    /// Removes books the app deleted on the server.
    public nonisolated func applyDeletion(bookIDs: [Int]) throws {
        try store.deleteBooks(ids: bookIDs)
    }

    // MARK: - Private

    private func begin() throws {
        guard !isRunning else { throw SyncError.alreadyRunning }
        isRunning = true
    }

    private func end() {
        isRunning = false
    }
}
