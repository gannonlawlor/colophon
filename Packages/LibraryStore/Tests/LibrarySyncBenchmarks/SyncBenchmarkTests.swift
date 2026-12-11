import CWAClient
import Darwin
import Foundation
import LibraryStore
import LibrarySync
import Testing

/// Large-library sync measurements against a live disposable CWA server (release plan 1.4,
/// docs/PERFORMANCE.md). Opt-in: every test is skipped unless `CWA_BENCH_URL` names a loopback
/// server. Run through `make bench-sync` (scripts/bench-sync.sh), which starts a matrix server,
/// loads the generated library (test-server/biglib.py) and samples the server's CPU meanwhile.
///
/// Each test writes one JSON object to `CWA_BENCH_OUT` (appended, one line per test) and prints it.
@Suite("Sync benchmark (live disposable server)", .serialized,
       .enabled(if: Bench.settings != nil, "set CWA_BENCH_URL, CWA_BENCH_USER and CWA_BENCH_PASSWORD (make bench-sync)"))
struct SyncBenchmarkTests {
    /// The first sync of an empty store in the app's order (AppModel.runFullSync): listing and
    /// OPDS, shelves, then the details pass; then a quick sync, a second full sync and store
    /// queries on the result. `CWA_BENCH_KEEP_DB` keeps a copy of the synced database for
    /// `quickSyncAfterChanges`.
    @Test func firstFullSync() async throws {
        let bench = try Bench()
        let store = try LibraryStore(url: bench.databaseURL)
        let remote = CountingRemote(bench.client)
        let engine = SyncEngine(remote: remote, store: store, configuration: Bench.engineConfiguration())
        let timeline = Timeline()
        let probe = ResponsivenessProbe(url: bench.url)
        let memory = MemorySampler()
        memory.start()
        probe.start()
        let start = Date()
        let report = try await engine.fullSync(includeDetails: false, progress: { timeline.note($0) })
        let cheap = Date().timeIntervalSince(start)
        try await engine.syncShelves(progress: { timeline.note($0) })
        let shelvesReady = Date().timeIntervalSince(start)
        let beforeDetails = remote.snapshot()
        let estimates = EstimateLog()
        let details = try await engine.refreshDetails(progress: { progress in
            timeline.note(progress)
            estimates.note(progress, at: Date().timeIntervalSince(start))
        })
        let total = Date().timeIntervalSince(start)
        let detailsRequests = remote.snapshot().since(beforeDetails)
        probe.stop()
        memory.stop()

        // Quick sync on the synced store (nothing new on the server), as on the next foreground.
        let before = remote.snapshot()
        let quickStart = Date()
        let quick = try await engine.quickSync()
        let quickEnrich = try await engine.enrich()
        let quickTime = Date().timeIntervalSince(quickStart)
        let quickRequests = remote.snapshot().since(before)

        // An immediate second full sync: what the daily full sync costs on an unchanged library.
        let secondBefore = remote.snapshot()
        let secondStart = Date()
        _ = try await engine.fullSync(includeDetails: false)
        try await engine.syncShelves()
        let secondDetails = try await engine.refreshDetails()
        let second = Date().timeIntervalSince(secondStart)
        let secondRequests = remote.snapshot().since(secondBefore)

        // The periodic refresh 31 days later: due books without and with the per-sync budget.
        let later = Date().addingTimeInterval(31 * 86_400)
        let interval = SyncEngine.Configuration().detailsRefreshInterval
        let dueUnbounded = try store.booksNeedingDetails(refreshBefore: later.addingTimeInterval(-interval)).count
        let laterEngine = SyncEngine(remote: remote, store: store, configuration: Bench.engineConfiguration(), now: { later })
        let dueBudgeted = try await laterEngine.detailsCandidateCount()

        let queries = try Bench.queryTimings(store)
        var result: [String: Any] = [
            "test": "firstFullSync",
            "order": "listing+opds, shelves, details",
            "books": try store.totalBookCount(),
            "listed": report.listed,
            "opdsBooks": report.enrichment.opdsBooks,
            "detailsFetched": details.detailsFetched,
            "detailsMissing": details.detailsMissing,
            "browsableSeconds": (timeline.end(of: "listing") ?? 0).rounded(2),
            "cheapPassesSeconds": cheap.rounded(2),
            "shelvesReadySeconds": shelvesReady.rounded(2),
            "totalSeconds": total.rounded(2),
            "detailsRequests": detailsRequests.dictionary,
            "detailsEstimates": estimates.summary(),
            "startEpoch": start.timeIntervalSince1970,
            "phases": timeline.summary(since: start),
            "requests": remote.snapshot().dictionary,
            "memoryPeakMB": memory.peakMB.rounded(1),
            "memoryStartMB": memory.startMB.rounded(1),
            "probe": probe.summary(),
            "quickSyncSeconds": quickTime.rounded(3),
            "quickSyncRequests": quickRequests.dictionary,
            "quickSyncReachedKnownBook": quick.reachedKnownBook,
            "quickSyncDetailsFetched": quickEnrich.detailsFetched,
            "secondFullSyncSeconds": second.rounded(2),
            "secondFullSyncRequests": secondRequests.dictionary,
            "secondFullSyncDetailsFetched": secondDetails.detailsFetched,
            "refreshDueAfter31DaysUnbounded": dueUnbounded,
            "refreshDueAfter31DaysBudgeted": dueBudgeted,
            "queriesMs": queries,
        ]
        result["databaseMB"] = (Bench.fileSizeMB(bench.databaseURL)).rounded(1)
        bench.record(result)
        if let keep = ProcessInfo.processInfo.environment["CWA_BENCH_KEEP_DB"] {
            try? FileManager.default.removeItem(atPath: keep)
            try store.copyDatabase(to: URL(fileURLWithPath: keep))
        }
        #expect(report.listed == (try store.totalBookCount()))
    }

    /// After `biglib.py change` (a few uploads and title edits on the server): what the next
    /// foreground sync (quick) sees, and what the next full listing sees. Needs `CWA_BENCH_DB`,
    /// a database kept by `firstFullSync`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CWA_BENCH_DB"] != nil, "set CWA_BENCH_DB"))
    func quickSyncAfterChanges() async throws {
        let bench = try Bench()
        let kept = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["CWA_BENCH_DB"]))
        try LibraryStore(url: kept).copyDatabase(to: bench.databaseURL)
        let store = try LibraryStore(url: bench.databaseURL)
        let remote = CountingRemote(bench.client)
        let engine = SyncEngine(remote: remote, store: store, configuration: Bench.engineConfiguration())
        let booksBefore = try store.totalBookCount()

        let quickStart = Date()
        let quick = try await engine.quickSync()
        let quickEnrich = try await engine.enrich()
        try await engine.syncShelves()
        let quickTime = Date().timeIntervalSince(quickStart)
        let quickRequests = remote.snapshot()
        let editedAfterQuick = try store.bookIDs(matching: BookQuery(searchText: "edited")).count

        let fullStart = Date()
        let full = try await engine.fullSync(includeDetails: false)
        let fullDetails = try await engine.refreshDetails()
        let fullTime = Date().timeIntervalSince(fullStart)
        let editedAfterFull = try store.bookIDs(matching: BookQuery(searchText: "edited")).count
        bench.record([
            "test": "quickSyncAfterChanges",
            "booksBefore": booksBefore,
            "quickSeconds": quickTime.rounded(3),
            "quickNewBooks": quick.newBookIDs.count,
            "quickDetailsFetched": quickEnrich.detailsFetched,
            "quickRequests": quickRequests.dictionary,
            "editedTitlesSeenAfterQuick": editedAfterQuick,
            "fullSeconds": fullTime.rounded(2),
            "fullUpdated": full.updated,
            "fullInserted": full.inserted,
            "fullDetailsFetched": fullDetails.detailsFetched,
            "editedTitlesSeenAfterFull": editedAfterFull,
            "books": try store.totalBookCount(),
        ])
    }

    /// Interrupting a first sync during the listing pass and during the details pass, then
    /// starting again (the app killed or suspended mid-sync): what is fetched twice.
    @Test func interruptedSyncResumes() async throws {
        let bench = try Bench()
        let store = try LibraryStore(url: bench.databaseURL)
        let remote = CountingRemote(bench.client)
        let configuration = Bench.engineConfiguration()

        // 1. Kill during the listing pass, at about half.
        let killAt = Bench.int("CWA_BENCH_KILL_LISTING_AT") ?? 10_000
        let first = SyncEngine(remote: remote, store: store, configuration: configuration)
        let listingTask = Task { try await first.fullSync(progress: { p in
            if p.phase == .listing, p.completed >= killAt { withUnsafeCurrentTask { $0?.cancel() } }
        }) }
        _ = await listingTask.result
        let afterKill = remote.snapshot()
        let storedAtKill = try store.totalBookCount()

        // 2. Next launch: a new engine on the same store. Kill again during the details pass.
        let second = SyncEngine(remote: remote, store: store, configuration: configuration)
        let detailsKillAt = Bench.int("CWA_BENCH_KILL_DETAILS_AT") ?? 400
        let resumeStart = Date()
        let resumeTask = Task { try await second.fullSync(progress: { p in
            if p.phase == .details, p.completed >= detailsKillAt { withUnsafeCurrentTask { $0?.cancel() } }
        }) }
        _ = await resumeTask.result
        let resumed = remote.snapshot().since(afterKill)
        let resumeTime = Date().timeIntervalSince(resumeStart)
        let pendingDetails = try store.booksNeedingDetails(refreshBefore: nil).count

        // 3. Next launch again: the app's foreground path (full sync no longer due → quick sync + enrich).
        let third = SyncEngine(remote: remote, store: store, configuration: configuration)
        let beforeThird = remote.snapshot()
        let fullDue = try await third.isFullSyncDue()
        let enrichStart = Date()
        let enrichment = try await third.enrich()
        let enrichTime = Date().timeIntervalSince(enrichStart)
        bench.record([
            "test": "interruptedSyncResumes",
            "storedAtListingKill": storedAtKill,
            "requestsBeforeListingKill": afterKill.dictionary,
            "resumeRequests": resumed.dictionary,
            "resumeSeconds": resumeTime.rounded(2),
            "detailsPendingAtSecondKill": pendingDetails,
            "fullSyncDueAfterSecondKill": fullDue,
            "enrichRequests": remote.snapshot().since(beforeThird).dictionary,
            "enrichDetailsFetched": enrichment.detailsFetched,
            "enrichSeconds": enrichTime.rounded(2),
            "books": try store.totalBookCount(),
        ])
        #expect(try store.booksNeedingDetails(refreshBefore: nil).isEmpty)
    }
}

// MARK: - Harness

struct Bench {
    static let settings: (url: String, credentials: Credentials)? = {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["CWA_BENCH_URL"], let user = env["CWA_BENCH_USER"], let password = env["CWA_BENCH_PASSWORD"],
              let host = URL(string: url)?.host, ["127.0.0.1", "localhost"].contains(host)
        else { return nil }
        return (url, Credentials(username: user, password: password))
    }()

    static func int(_ name: String) -> Int? { ProcessInfo.processInfo.environment[name].flatMap(Int.init) }

    static func engineConfiguration() -> SyncEngine.Configuration {
        var configuration = SyncEngine.Configuration()
        if let value = int("CWA_BENCH_DETAIL_CONCURRENCY") { configuration.detailConcurrency = value }
        return configuration
    }

    static func fileSizeMB(_ url: URL) -> Double {
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        let bytes = paths.compactMap { try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? Int }.reduce(0, +)
        return Double(bytes) / 1_048_576
    }

    /// Medians (ms) of the store reads the library screens run.
    static func queryTimings(_ store: LibraryStore) throws -> [String: Double] {
        func median(_ body: () throws -> Void) rethrows -> Double {
            var times: [Double] = []
            for _ in 0..<7 {
                let start = DispatchTime.now().uptimeNanoseconds
                try body()
                times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            return times.sorted()[times.count / 2].rounded(2)
        }
        var result: [String: Double] = [:]
        result["idsDateAdded"] = try median { _ = try store.bookIDs(matching: BookQuery()) }
        result["idsTitle"] = try median { _ = try store.bookIDs(matching: BookQuery(sort: .title, ascending: true)) }
        result["idsAuthor"] = try median { _ = try store.bookIDs(matching: BookQuery(sort: .author, ascending: true)) }
        result["idsSeries"] = try median { _ = try store.bookIDs(matching: BookQuery(sort: .series, ascending: true)) }
        result["searchWord"] = try median { _ = try store.bookIDs(matching: BookQuery(searchText: "garden")) }
        result["searchPrefix"] = try median { _ = try store.bookIDs(matching: BookQuery(searchText: "ga")) }
        let tags = try store.facetValues(.tag)
        result["facetTags"] = try median { _ = try store.facetValues(.tag) }
        result["facetAuthors"] = try median { _ = try store.facetValues(.author) }
        if let tag = tags.max(by: { $0.bookCount < $1.bookCount }), let id = tag.valueID {
            var filter = BookFilter()
            filter.tagIDs = [id]
            filter.read = .unread
            result["filterTagUnreadByAuthor"] = try median {
                _ = try store.bookIDs(matching: BookQuery(sort: .author, ascending: true, filter: filter))
            }
        }
        result["count"] = try median { _ = try store.totalBookCount() }
        return result
    }

    let url: String
    let client: CWAClient
    let databaseURL: URL
    let outURL: URL?

    init() throws {
        guard let settings = Bench.settings else { throw CocoaError(.featureUnsupported) }
        let env = ProcessInfo.processInfo.environment
        url = settings.url
        let cache = URL(fileURLWithPath: env["CWA_BENCH_CACHE_DIR"] ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let folder = cache.appendingPathComponent("bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        databaseURL = folder.appendingPathComponent("library.sqlite")
        outURL = env["CWA_BENCH_OUT"].map(URL.init(fileURLWithPath:))
        let storage = URLSessionConfiguration.ephemeral.httpCookieStorage ?? HTTPCookieStorage.shared
        client = CWAClient(session: CWASession(
            configuration: try ServerConfiguration(serverURL: settings.url, userAgent: "Colophon-Bench/1"),
            transport: URLSessionTransport(cookieStorage: storage),
            credentialProvider: StaticCredentialProvider(settings.credentials),
            rateLimiter: LoginRateLimiter(store: FileLoginAttemptStore(url: cache.appendingPathComponent("bench-login-attempts.json")))
        ))
    }

    func record(_ result: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) else { return }
        print("BENCH " + String(decoding: data, as: UTF8.self))
        if let outURL {
            if !FileManager.default.fileExists(atPath: outURL.path) { FileManager.default.createFile(atPath: outURL.path, contents: nil) }
            if let handle = try? FileHandle(forWritingTo: outURL) {
                handle.seekToEndOfFile()
                handle.write(data + Data("\n".utf8))
                try? handle.close()
            }
        }
    }
}

extension Double {
    func rounded(_ places: Int) -> Double {
        let factor = pow(10, Double(places))
        return (self * factor).rounded() / factor
    }
}

/// Counts and times the engine's server calls by kind.
final class CountingRemote: LibraryRemote, @unchecked Sendable {
    struct Snapshot {
        var counts: [String: Int] = [:]
        var seconds: [String: Double] = [:]
        func since(_ earlier: Snapshot) -> Snapshot {
            var result = Snapshot()
            for (key, value) in counts { result.counts[key] = value - (earlier.counts[key] ?? 0) }
            for (key, value) in seconds { result.seconds[key] = value - (earlier.seconds[key] ?? 0) }
            return result
        }
        var dictionary: [String: Any] {
            var result: [String: Any] = [:]
            for (key, count) in counts where count > 0 {
                result[key] = ["count": count, "seconds": (seconds[key] ?? 0).rounded(2)]
            }
            return result
        }
    }

    private let inner: CWAClient
    private let lock = NSLock()
    private var state = Snapshot()

    init(_ inner: CWAClient) { self.inner = inner }

    func snapshot() -> Snapshot { lock.withLock { state } }

    private func timed<T>(_ kind: String, _ body: () async throws -> T) async rethrows -> T {
        let start = Date()
        defer {
            let elapsed = Date().timeIntervalSince(start)
            lock.withLock {
                state.counts[kind, default: 0] += 1
                state.seconds[kind, default: 0] += elapsed
            }
        }
        return try await body()
    }

    var supportsFeeds: Bool { inner.supportsFeeds }
    var supportsDetailsRoute: Bool { inner.supportsDetailsRoute }
    func fetchListPage(offset: Int, limit: Int) async throws -> BookListPage {
        try await timed("listbooks") { try await inner.fetchListPage(offset: offset, limit: limit) }
    }
    func fetchOPDSPage(offset: Int) async throws -> OPDSBookPage {
        try await timed("opds") { try await inner.fetchOPDSPage(offset: offset) }
    }
    func fetchDetails(uuid: String) async throws -> RemoteBookDetails? {
        try await timed("details") { try await inner.fetchDetails(uuid: uuid) }
    }
    func fetchPageDetails(bookID: Int) async throws -> RemoteBookDetails? {
        try await timed("pageDetails") { try await inner.fetchPageDetails(bookID: bookID) }
    }
    func fetchShelves() async throws -> [RemoteShelf] {
        try await timed("shelves") { try await inner.fetchShelves() }
    }
    func fetchShelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry] {
        try await timed("shelfBooks") { try await inner.fetchShelfBooks(shelf) }
    }
    func fetchAccountLocale() async throws -> String? {
        try await timed("locale") { try await inner.fetchAccountLocale() }
    }
}

/// When each phase started and ended.
final class Timeline: @unchecked Sendable {
    private let lock = NSLock()
    private var first: [String: Date] = [:]
    private var last: [String: Date] = [:]

    func note(_ progress: SyncProgress) {
        let now = Date()
        lock.withLock {
            if first[progress.phase.rawValue] == nil { first[progress.phase.rawValue] = now }
            last[progress.phase.rawValue] = now
        }
    }

    /// Seconds from the first progress report of any phase to the last of `phase`.
    func end(of phase: String) -> Double? {
        lock.withLock {
            guard let begin = first.values.min(), let end = last[phase] else { return nil }
            return end.timeIntervalSince(begin)
        }
    }

    func summary(since start: Date) -> [String: Any] {
        lock.withLock {
            var result: [String: Any] = [:]
            for (phase, begin) in first {
                result[phase] = ["start": begin.timeIntervalSince(start).rounded(2),
                                 "end": (last[phase] ?? begin).timeIntervalSince(start).rounded(2)]
            }
            return result
        }
    }
}

/// The process's physical footprint (what iOS's memory limit counts), sampled every 50 ms.
final class MemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var initial: UInt64 = 0
    private var timer: DispatchSourceTimer?

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    func start() {
        initial = Self.footprint()
        peak = initial
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            let value = Self.footprint()
            self?.lock.withLock { if value > self!.peak { self!.peak = value } }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() { timer?.cancel(); timer = nil }
    var peakMB: Double { lock.withLock { Double(peak) / 1_048_576 } }
    var startMB: Double { Double(initial) / 1_048_576 }
}

/// Another client using the server during the sync: one `GET /login` (a rendered page through
/// the same server process) a second, timing each answer.
final class ResponsivenessProbe: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var samples: [Double] = []
    private var failures = 0
    private var task: Task<Void, Never>?

    init(url: String) { self.url = URL(string: url + "/login")! }

    func start() {
        let url = self.url
        task = Task.detached { [weak self] in
            let session = URLSession(configuration: .ephemeral)
            while !Task.isCancelled {
                var request = URLRequest(url: url)
                request.timeoutInterval = 30
                let begin = Date()
                let ok = ((try? await session.data(for: request))?.1 as? HTTPURLResponse)?.statusCode == 200
                let elapsed = Date().timeIntervalSince(begin)
                self?.lock.withLock {
                    if ok { self?.samples.append(elapsed) } else { self?.failures += 1 }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() { task?.cancel(); task = nil }

    func summary() -> [String: Any] {
        lock.withLock {
            let sorted = samples.sorted()
            func pct(_ p: Double) -> Double { sorted.isEmpty ? 0 : (sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] * 1000).rounded() }
            return ["samples": sorted.count, "failures": failures, "p50ms": pct(0.5), "p90ms": pct(0.9),
                    "p99ms": pct(0.99), "maxMs": ((sorted.last ?? 0) * 1000).rounded()]
        }
    }
}

/// How the details pass's time estimate compared with what happened: the estimate at about
/// 10 %, 25 % and 50 %, against the pass's real end.
final class EstimateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [(fraction: Double, at: Double, remaining: Double)] = []
    private var end: Double = 0

    func note(_ progress: SyncProgress, at seconds: Double) {
        guard progress.phase == .details, let total = progress.total, total > 0 else { return }
        lock.withLock {
            end = seconds
            if let remaining = progress.estimatedSecondsRemaining {
                samples.append((Double(progress.completed) / Double(total), seconds, remaining))
            }
        }
    }

    func summary() -> [String: Any] {
        lock.withLock {
            var result: [String: Any] = [:]
            for mark in [0.1, 0.25, 0.5] {
                guard let sample = samples.first(where: { $0.fraction >= mark }) else { continue }
                result["at\(Int(mark * 100))pct"] = ["estimatedEnd": (sample.at + sample.remaining).rounded(1),
                                                    "actualEnd": end.rounded(1)]
            }
            return result
        }
    }
}
