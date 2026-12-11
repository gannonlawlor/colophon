import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Testing
import UploadKit
@testable import Colophon

/// A transport whose server is down (or comes back): every request fails with "cannot connect"
/// until `up` is set, then answers like `FakeServerTransport`.
final class SwitchableTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _up = false
    private var _requests: [String] = []
    let server = FakeServerTransport()

    var up: Bool {
        get { lock.withLock { _up } }
        set { lock.withLock { _up = newValue } }
    }
    var requests: [String] { lock.withLock { _requests } }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let path = request.url?.path ?? ""
        let isUp = lock.withLock { () -> Bool in
            _requests.append((request.httpMethod ?? "GET") + " " + path)
            return _up
        }
        guard isUp else { throw URLError(.cannotConnectToHost) }
        return try await server.send(request)
    }

    func clearCookies() async { await server.clearCookies() }
}

@Suite("offline state machine")
struct ReachabilityMachineTests {
    let now = Date(timeIntervalSince1970: 1000)

    @Test func aFailedRequestIsCheckedBeforeDecidingAndRecoveryIsAnnouncedOnce() {
        var machine = ReachabilityMachine()
        #expect(machine.handle(.requestFailed(deviceOffline: false, message: "x"), now: now) == [.probe])
        #expect(machine.availability == .checking)
        #expect(machine.handle(.requestFailed(deviceOffline: false, message: "x"), now: now).isEmpty, "one probe at a time")
        #expect(machine.handle(.probeFailed(deviceOffline: false, message: "refused"), now: now) == [.scheduleRetry(5)])
        #expect(machine.availability == .unavailable(.serverUnreachable("refused"), since: now))
        #expect(machine.handle(.retry, now: now.addingTimeInterval(5)) == [.probe])
        #expect(machine.handle(.probeFailed(deviceOffline: false, message: "refused"), now: now.addingTimeInterval(5)) == [.scheduleRetry(10)])
        #expect(machine.availability == .unavailable(.serverUnreachable("refused"), since: now), "keeps the first moment")
        #expect(machine.handle(.retry, now: now) == [.probe])
        #expect(machine.handle(.probeSucceeded, now: now) == [.recovered])
        #expect(machine.availability == .available)
        #expect(machine.failedProbes == 0)
        #expect(machine.handle(.requestSucceeded, now: now).isEmpty, "recovery is announced once")
    }

    @Test func aTransientFailureThatProbesFineIsNotARecovery() {
        var machine = ReachabilityMachine()
        _ = machine.handle(.requestFailed(deviceOffline: false, message: "timeout"), now: now)
        #expect(machine.handle(.probeSucceeded, now: now).isEmpty)
        #expect(machine.availability == .available)
    }

    @Test func networkPathDrivesDeviceOffline() {
        var machine = ReachabilityMachine()
        #expect(machine.handle(.pathChanged(satisfied: true), now: now).isEmpty, "already available")
        #expect(machine.handle(.pathChanged(satisfied: false), now: now).isEmpty)
        #expect(machine.availability == .unavailable(.deviceOffline, since: now))
        #expect(machine.handle(.pathChanged(satisfied: true), now: now) == [.probe], "back on a network: ask the server")
        #expect(machine.handle(.probeSucceeded, now: now) == [.recovered])
    }

    @Test func retryIsIgnoredWhileAvailableAndBackoffIsCapped() {
        var machine = ReachabilityMachine()
        #expect(machine.handle(.retry, now: now).isEmpty)
        #expect(ReachabilityMachine.backoff(afterFailures: 1) == 5)
        #expect(ReachabilityMachine.backoff(afterFailures: 3) == 20)
        #expect(ReachabilityMachine.backoff(afterFailures: 9) == 60)
    }

    @Test func aRealAnswerEndsUnavailabilityWithoutWaitingForTheProbe() {
        var machine = ReachabilityMachine()
        _ = machine.handle(.requestFailed(deviceOffline: false, message: "x"), now: now)
        _ = machine.handle(.probeFailed(deviceOffline: true, message: "offline"), now: now)
        #expect(machine.availability == .unavailable(.deviceOffline, since: now))
        #expect(machine.handle(.requestSucceeded, now: now) == [.recovered])
    }
}

@Suite("reachability transport and coordinator")
@MainActor
struct ReachabilityTransportTests {
    @Test func failsFastWhileUnavailableButLetsTheProbeThrough() async throws {
        let inner = SwitchableTransport()
        let reporter = ReachabilityReporter()
        let transport = ReachabilityTransport(inner: inner, reporter: reporter)
        reporter.update(availability: .unavailable(.serverUnreachable("x"), since: .now))
        await #expect(throws: URLError.self) { try await transport.send(URLRequest(url: URL(string: "http://cwa.test/ajax/listbooks")!)) }
        #expect(inner.requests.isEmpty, "failed on the device, nothing sent")
        inner.up = true
        let health = try await transport.send(URLRequest(url: URL(string: "http://cwa.test/health")!))
        #expect(health.statusCode == 200)
        #expect(inner.requests == ["GET /health"])
    }

    /// A reverse proxy's 502/503/504 for a request (not the probe) is reported as a proxy error,
    /// which starts a failover round when the profile has other addresses.
    @Test func aProxyErrorIsReported() async throws {
        struct Answer: HTTPTransport {
            let status: Int
            func send(_ request: URLRequest) async throws -> HTTPResponse {
                HTTPResponse(statusCode: status, url: request.url!)
            }
            func clearCookies() async {}
        }
        for (status, expected) in [(502, 1), (503, 1), (504, 1), (500, 0), (200, 0)] {
            let reporter = ReachabilityReporter()
            let count = Counter()
            reporter.setProxyErrorHandler { count.add() }
            let transport = ReachabilityTransport(inner: Answer(status: status), reporter: reporter)
            _ = try await transport.send(URLRequest(url: URL(string: "https://books.test/ajax/listbooks")!))
            _ = try await transport.send(URLRequest(url: URL(string: "https://books.test/health")!))
            #expect(count.value == expected, "HTTP \(status)")
        }
    }

    @Test func coordinatorProbesBacksOffAndRecovers() async throws {
        let reporter = ReachabilityReporter()
        let reachability = ServerReachability(reporter: reporter)
        let sleeper = ManualSleeper()
        reachability.sleep = { seconds in try await sleeper.sleep(.seconds(seconds)) }
        var serverUp = false
        var probes = 0
        var recovered = 0
        reachability.probe = {
            probes += 1
            return serverUp ? nil : URLError(.cannotConnectToHost)
        }
        reachability.onRecovered = { recovered += 1 }

        reachability.handle(.requestFailed(deviceOffline: false, message: "refused"))
        await waitUntil { reachability.availability.isUnavailable }
        #expect(probes == 1)
        #expect(reachability.writeBlockReason != nil)
        #expect(reporter.isFailingFast)
        await waitUntil { sleeper.pendingCount == 1 }
        #expect(sleeper.requested == [.seconds(5)])

        sleeper.advance()
        await waitUntil { probes == 2 }
        await waitUntil { sleeper.pendingCount == 1 }
        #expect(sleeper.requested.last == .seconds(10), "backs off")

        serverUp = true
        sleeper.advance()
        await waitUntil { reachability.availability == .available }
        #expect(recovered == 1)
        #expect(!reporter.isFailingFast)
        #expect(reachability.writeBlockReason == nil)
    }
}

@Suite("offline covers")
struct OfflineCoverTests {
    func store() -> OfflineCoverStore {
        OfflineCoverStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("offline-\(UUID().uuidString)"))
    }

    @Test func storeKeepsOneVersionPerBookAndPrunes() throws {
        let store = store()
        defer { store.removeAll() }
        let old = Date(timeIntervalSince1970: 100)
        let new = Date(timeIntervalSince1970: 200)
        try store.save(Data(count: 10), host: "h", bookID: 1, lastModified: old)
        #expect(store.contains(host: "h", bookID: 1, lastModified: old))
        try store.save(Data(count: 30), host: "h", bookID: 1, lastModified: new)
        #expect(!store.contains(host: "h", bookID: 1, lastModified: old), "the old version is replaced")
        #expect(store.data(host: "h", bookID: 1, lastModified: new)?.count == 30)
        try store.save(Data(count: 5), host: "h", bookID: 2, lastModified: nil)
        #expect(store.usage(host: "h").count == 2)
        #expect(store.usage(host: "h").bytes == 35)
        // A fresh instance reads the same files back.
        let reopened = OfflineCoverStore(root: store.root)
        #expect(reopened.contains(host: "h", bookID: 2, lastModified: nil))
        reopened.prune(host: "h", keeping: [2])
        #expect(reopened.usage(host: "h").count == 1)
        #expect(!FileManager.default.fileExists(atPath: store.root.appendingPathComponent("h/1-200.img").path))
    }

    @Test func prefetchSkipsStoredCoversAndBooksWithoutOne() async throws {
        let store = store()
        defer { store.removeAll() }
        try store.save(Data(count: 1), host: "h", bookID: 1, lastModified: nil)
        let fetched = Locked<[Int]>([])
        let books = [CoverReference(id: 1, hasCover: true, lastModified: nil), CoverReference(id: 2, hasCover: true, lastModified: nil),
                     CoverReference(id: 3, hasCover: false, lastModified: nil), CoverReference(id: 4, hasCover: true, lastModified: nil)]
        let job = CoverPrefetchJob(host: "h", books: books, store: store, fetch: { id in
            fetched.mutate { $0.append(id) }
            if id == 4 { throw URLError(.badServerResponse) }
            return Data(count: 100)
        })
        #expect(job.missing.map(\.id) == [2, 4])
        let result = await job.run { _ in }
        #expect(Set(fetched.value) == [2, 4])
        #expect(result.total == 3)
        #expect(result.done == 2, "one already stored, one downloaded")
        #expect(result.failed == 1)
        #expect(result.bytes == 100)
        // Resuming tries only what is still missing.
        #expect(job.missing.map(\.id) == [4])
    }

    @Test func prefetchWaitsForTheNetworkAndStopsWhenCancelled() async throws {
        let store = store()
        defer { store.removeAll() }
        let allowed = Locked(false)
        let fetched = Locked(0)
        let books = (1...20).map { CoverReference(id: $0, hasCover: true, lastModified: nil) }
        var job = CoverPrefetchJob(host: "h", books: books, store: store, fetch: { _ in
            fetched.mutate { $0 += 1 }
            try await Task.sleep(for: .milliseconds(20))
            return Data(count: 1)
        }, concurrency: 2)
        job.mayUseNetwork = { allowed.value }
        job.waitInterval = .milliseconds(5)
        let waiting = Locked(false)
        let task = Task { await job.run { progress in if progress.isWaiting { waiting.mutate { $0 = true } } } }
        try await Task.sleep(for: .milliseconds(60))
        #expect(fetched.value == 0, "Wi-Fi only / server down: nothing downloaded")
        #expect(waiting.value)
        allowed.mutate { $0 = true }
        while fetched.value < 3 { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        let result = await task.value
        #expect(result.done < 20, "cancelled part way")
        #expect(store.usage(host: "h").count == result.done)
        let resumed = await job.run { _ in }
        #expect(resumed.done == 20, "resumes where it stopped")
    }

    @Test func estimateUsesTheAverageOnceThereAreEnoughSamples() {
        #expect(CoverPrefetchJob.estimatedBytes(missing: 10, usage: (0, 0)) == 10 * 12 * 1024)
        #expect(CoverPrefetchJob.estimatedBytes(missing: 10, usage: (20, 20 * 8_000)) == 80_000)
    }
}

/// A tiny lock-protected box for test closures.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value { lock.withLock { _value } }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&_value) } }
}

@Suite("offline launch")
@MainActor
struct OfflineLaunchTests {
    /// A cold launch with the server unreachable after an earlier sync: the library opens from
    /// the device, nothing tries to log in, writes are off, and everything recovers by itself.
    @Test func coldLaunchWithTheServerDownBrowsesLocallyAndRecovers() async throws {
        let transport = SwitchableTransport()
        let accounts = InMemoryAccountStore()
        let limiter = LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10))
        let store = try LibraryStore.inMemory()
        let books = (1...6).map { id in
            BookInput(id: id, uuid: "u\(id)", title: id == 3 ? "Dracula" : "Book \(id)", titleSort: "Book \(id)",
                      authors: [id.isMultiple(of: 2) ? "Jane Austen" : "Bram Stoker"], authorSort: "x",
                      tags: id == 3 ? ["Horror"] : [], languages: ["English"], comments: id == 3 ? "<p>Count.</p>" : nil,
                      hasCover: id != 5, dateAdded: Date(timeIntervalSince1970: TimeInterval(id * 100)))
        }
        _ = try store.upsertBooks(books)
        try store.replaceShelves([ShelfInput(serverID: 1, kind: .regular, name: "To Read", isPublic: false, bookIDs: [3, 4])])
        try store.setSyncDate(Date(), for: SyncStateKey.lastFullSync)
        try accounts.save(StoredAccount(serverURL: "http://cwa.test", username: "editor", password: "secret", customHeaders: []))
        let dependencies = AppDependencies(accountStore: accounts, libraryStore: store, rateLimiter: limiter, transport: transport,
                                           offlineCoverRoot: FileManager.default.temporaryDirectory.appendingPathComponent("oc-\(UUID().uuidString)"))
        let app = AppModel(dependencies: dependencies)
        let sleeper = ManualSleeper()
        app.reachability.sleep = { seconds in try await sleeper.sleep(.seconds(seconds)) }

        await app.start(resetFirst: false)
        #expect(app.route == .main, "opens the library without waiting for the server")
        await waitUntil { app.reachability.availability.isUnavailable }
        await waitUntil { !app.isSyncing }
        #expect(app.writeBlockReason != nil)
        #expect(app.covers?.serverUnavailable == true)
        #expect(!transport.requests.contains("POST /login"), "no login attempt while the server is down")
        #expect(await limiter.recentAttempts(for: "editor").isEmpty, "the login budget is untouched")

        // Everything browsable comes from the device.
        #expect(try store.totalBookCount() == 6)
        #expect(try store.search("drac").map(\.id) == [3])
        let austen = try #require(try store.facetValues(.author).first { $0.name == "Jane Austen" })
        var byAusten = BookFilter()
        byAusten.authorIDs = [try #require(austen.valueID)]
        #expect(try store.bookCount(matching: BookQuery(filter: byAusten)) == 3)
        #expect(try store.bookDetail(id: 3)?.shelves.map(\.name) == ["To Read"])
        #expect(try store.shelves().first?.bookCount == 2)
        #expect(try store.attentionCounts([.noCover])[.noCover]?.matching == 1)

        // Probes back off without logging in; the server comes back and the app catches up.
        let sentBefore = transport.requests.count
        await waitUntil { sleeper.pendingCount == 1 }
        transport.up = true
        sleeper.advance()
        await waitUntil { app.reachability.availability == .available }
        await waitUntil { !app.isSyncing && transport.requests.contains("GET /ajax/listbooks") }
        #expect(transport.requests.dropFirst(sentBefore).first == "GET /health", "recovery starts with the health probe")
        #expect(app.writeBlockReason == nil)
    }

    @Test func uploadsWaitForTheServerAndStartWhenItIsBack() async throws {
        let inbox = UploadInbox(root: FileManager.default.temporaryDirectory.appendingPathComponent("uploads-\(UUID().uuidString)"))
        defer { inbox.removeAll() }
        let center = UploadCenter(inbox: inbox)
        center.client = CWAClient(configuration: try ServerConfiguration(serverURL: "http://cwa.test"), credentialProvider: nil)
        var available = false
        var started: [String] = []
        center.isServerAvailable = { available }
        center.starter = { item, _ in started.append(item.fileName) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        try Data("book".utf8).write(to: file)
        center.add([file])
        #expect(center.items.first?.state == .waiting)
        #expect(center.held.count == 1)
        #expect(started.isEmpty, "not started while the server is down (it would fail and drop the file)")
        available = true
        center.resumeWaiting()
        await waitUntil { started.count == 1 }
        #expect(center.held.isEmpty)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
