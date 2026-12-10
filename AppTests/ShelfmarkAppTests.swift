#if SHELFMARK
import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import Colophon

// MARK: - Support

/// A Shelfmark clock that only moves when a test says so: `sleep` suspends until `advance()`.
final class ManualShelfmarkClock: ShelfmarkClock, @unchecked Sendable {
    private let lock = NSLock()
    private var _now = Date(timeIntervalSince1970: 1_800_000_000)
    private var pending: [(UUID, TimeInterval, CheckedContinuation<Void, any Error>)] = []
    private var cancelled: Set<UUID> = []
    private var _sleeps: [TimeInterval] = []

    var now: Date { lock.withLock { _now } }
    var sleeps: [TimeInterval] { lock.withLock { _sleeps } }
    var pendingCount: Int { lock.withLock { pending.count } }

    func sleep(seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let early = lock.withLock { () -> Bool in
                    _sleeps.append(seconds)
                    if cancelled.remove(id) != nil { return true }
                    pending.append((id, seconds, continuation))
                    return false
                }
                if early { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                if let index = pending.firstIndex(where: { $0.0 == id }) { return pending.remove(at: index).2 }
                cancelled.insert(id)
                return nil
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// Moves the time on without waking anyone (time passing while the app is in the background).
    func move(by seconds: TimeInterval) {
        lock.withLock { _now = _now.addingTimeInterval(seconds) }
    }

    /// Wakes every sleeper, moving the time on by the longest sleep.
    func advance() {
        let woken = lock.withLock { () -> [CheckedContinuation<Void, any Error>] in
            let longest = pending.map(\.1).max() ?? 0
            _now = _now.addingTimeInterval(longest)
            defer { pending = [] }
            return pending.map(\.2)
        }
        for continuation in woken { continuation.resume() }
    }
}

/// A clock whose sleeps return at once (time still moves), for bounded polls.
struct InstantShelfmarkClock: ShelfmarkClock {
    final class Time: @unchecked Sendable {
        let lock = NSLock()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }
    let time = Time()
    var now: Date { time.lock.withLock { time.now } }
    func sleep(seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        time.lock.withLock { time.now = time.now.addingTimeInterval(seconds) }
        await Task.yield()
    }
}

/// A library bridge that finds the book after a number of attempts.
final class FakeShelfmarkBridge: ShelfmarkLibraryBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var _syncs = 0
    private var _lookups: [(title: String, since: Date?)] = []
    let bookID: Int?
    let foundAfter: Int
    let attention: Bool

    init(bookID: Int?, foundAfter: Int = 1, attention: Bool = false) {
        self.bookID = bookID
        self.foundAfter = foundAfter
        self.attention = attention
    }

    var syncs: Int { lock.withLock { _syncs } }
    var lookups: [(title: String, since: Date?)] { lock.withLock { _lookups } }

    func syncLibrary() async { lock.withLock { _syncs += 1 } }
    func arrivedBook(title: String, authors: String, isbns: [String], since: Date?) async -> Int? {
        lock.withLock {
            _lookups.append((title, since))
            return _lookups.count >= foundAfter ? bookID : nil
        }
    }
    func needsAttention(bookID: Int) async -> Bool { attention }
}

@MainActor
private func makeCenter(requester: Bool = false, stored: Bool = true, bridge: any ShelfmarkLibraryBridge = FakeShelfmarkBridge(bookID: 84),
                        clock: any ShelfmarkClock = ManualShelfmarkClock(), navigator: AppNavigator = AppNavigator())
    -> (ShelfmarkCenter, ShelfmarkStubServer) {
    let stub = ShelfmarkStubServer(requester: requester, latency: .zero)
    let store = InMemoryShelfmarkConnectionStore(stored ? stub.connection : nil)
    let center = ShelfmarkCenter(store: store, makeTransport: { stub }, navigator: navigator, defaults: freshDefaults(),
                                 bridge: bridge, clock: clock)
    return (center, stub)
}

@MainActor
private func connect(_ center: ShelfmarkCenter) async throws {
    center.start()
    await waitUntil { center.state == .connected || { if case .unavailable = center.state { true } else { false } }() }
    #expect(center.state == .connected)
}

private func watchedDownload(at date: Date) -> WatchedShelfmarkDownload {
    WatchedShelfmarkDownload(taskID: "t", title: "Frankenstein", authors: "Mary Shelley", isbns: [],
                             source: "direct_download", format: "epub", startedAt: date)
}

private let frankenstein = ShelfmarkBook(provider: "openlibrary", providerID: "OL450063W", title: "Frankenstein",
                                         authors: ["Mary Wollstonecraft Shelley"])

private func libraryStore() throws -> LibraryStore {
    let store = try LibraryStore.inMemory()
    try store.upsertBooks([
        BookInput(id: 84, uuid: "u84", title: "Frankenstein", titleSort: "Frankenstein", authors: ["Mary Wollstonecraft Shelley"],
                  authorSort: "Shelley, Mary Wollstonecraft", dateAdded: Date(timeIntervalSince1970: 1_790_000_000)),
        BookInput(id: 1342, uuid: "u1342", title: "Pride and Prejudice", titleSort: "Pride and Prejudice", authors: ["Jane Austen"],
                  authorSort: "Austen, Jane", dateAdded: Date(timeIntervalSince1970: 1_790_000_100)),
    ])
    try store.setIdentifiers([(type: "isbn", value: "9780141439518")], bookID: 1342)
    return store
}

// MARK: - Connection

@Suite("Shelfmark connection")
@MainActor
struct ShelfmarkConnectionTests {
    @Test func apiKeyNeedsHTTPSExceptOnLoopback() throws {
        func config(_ url: String, _ method: StoredShelfmarkConnection.Method) throws -> ShelfmarkConfiguration {
            try StoredShelfmarkConnection(serverURL: url, method: method, apiKey: "k", username: "u", password: "p")
                .configuration(libraryCredentials: nil)
        }
        #expect(throws: ShelfmarkError.httpsRequired) { try config("http://shelfmark.example.com", .apiKey) }
        #expect(throws: ShelfmarkError.httpsRequired) { try config("http://192.168.1.20:8084", .apiKey) }
        _ = try config("https://shelfmark.example.com", .apiKey)
        _ = try config("shelfmark.example.com", .apiKey) // https is assumed
        _ = try config("http://127.0.0.1:18084", .apiKey)
        _ = try config("http://localhost:8084", .apiKey)
        _ = try config("http://[::1]:8084", .apiKey)
        // Passwords follow the app's CWA rule (plain http allowed on the local network).
        _ = try config("http://192.168.1.20:8084", .password)
        #expect(throws: ShelfmarkError.invalidServerURL) { try config("ftp://x", .password) }
    }

    @Test func customHeadersAreTrimmedAndBlankNamesDropped() throws {
        var connection = StoredShelfmarkConnection(serverURL: "https://s.example", method: .apiKey, apiKey: "k")
        connection.customHeaders = [CustomHeader(name: " CF-Access-Client-Id ", value: "id"), CustomHeader(name: "  ", value: "x")]
        let configuration = try connection.configuration(libraryCredentials: nil)
        #expect(configuration.customHeaders == ["CF-Access-Client-Id": "id"])
    }

    @Test func storedConnectionRoundTrips() throws {
        let store = InMemoryShelfmarkConnectionStore()
        #expect(try store.load() == nil)
        let connection = StoredShelfmarkConnection(serverURL: "https://s.example", method: .apiKey, apiKey: "secret",
                                                   apiKeyHeader: .xApiKey)
        try store.save(connection)
        #expect(try store.load() == connection)
        let data = try JSONEncoder().encode(connection)
        #expect(try JSONDecoder().decode(StoredShelfmarkConnection.self, from: data) == connection)
        try store.delete()
        #expect(try store.load() == nil)
    }

    @Test func connectingReadsVersionUserAndAbilities() async throws {
        let (center, _) = makeCenter()
        #expect(!center.isConfigured)
        center.start()
        #expect(center.isConfigured, "a stored connection shows the UI before validation finishes")
        await waitUntil { center.state == .connected }
        let info = try #require(center.info)
        #expect(info.version == "v1.8.0")
        #expect(info.isAdmin && info.username == "stubadmin")
        let caps = try #require(center.capabilities)
        #expect(caps.canSearchReleases())
        #expect(caps.canReviewRequests)
        #expect(info.seriesCapability == nil, "Open Library has no view_series")
    }

    @Test func requesterMayOnlyRequestBooks() async throws {
        let (center, _) = makeCenter(requester: true)
        try await connect(center)
        let caps = try #require(center.capabilities)
        #expect(!(center.info?.isAdmin ?? true))
        #expect(caps.canRequestBook())
        #expect(!caps.canReviewRequests)
    }

    @Test func noStoredConnectionMeansNoShelfmark() {
        let (center, _) = makeCenter(stored: false)
        center.start()
        #expect(!center.isConfigured)
        center.openSearch(ShelfmarkSearchRequest(text: "x"))
        #expect(center.pendingSearch == nil, "searches are ignored without a connection")
    }

    @Test func removingForgetsEverythingAndLeavesShelfmark() async throws {
        let navigator = AppNavigator()
        let (center, _) = makeCenter(navigator: navigator)
        try await connect(center)
        #expect(navigator.tab(for: .shelfmark) == .findBook, "connected: Find Book has a tab")
        let before = center.searchRequestID
        center.openSearch(ShelfmarkSearchRequest(text: "frankenstein"))
        #expect(navigator.destination == .shelfmark)
        #expect(navigator.tab == .findBook)
        #expect(center.searchRequestID == before + 1, "the tab returns to its search")
        center.preferences.showsFindBookTab = false
        #expect(!center.showsFindBookTab)
        #expect(navigator.tab == .settings, "switched off: Find Book is pushed under Settings")
        center.preferences.showsFindBookTab = true
        #expect(center.pendingSearch?.text == "frankenstein")
        await center.remove()
        #expect(!center.isConfigured && center.client == nil && center.info == nil)
        #expect(center.pendingSearch == nil)
        #expect(navigator.destination == .library)
    }
}

// MARK: - CWA auth mode ("My Library Sign-In")

/// A Shelfmark in `AUTH_METHOD=cwa` that accepts one CWA account; everything after sign-in is the
/// stub server's. Records the login bodies and whether any request carried a CWA cookie.
final class CWAModeShelfmarkTransport: ShelfmarkTransport, @unchecked Sendable {
    let inner = ShelfmarkStubServer(requester: true, latency: .zero)
    let username: String
    let password: String
    private let lock = NSLock()
    private var _logins: [[String: String]] = []
    private var _cookieHeaders: [String] = []

    init(username: String, password: String) {
        self.username = username
        self.password = password
    }

    var logins: [[String: String]] { lock.withLock { _logins } }
    var cookieHeaders: [String] { lock.withLock { _cookieHeaders } }

    func clearCookies() async {}

    func send(_ request: URLRequest) async throws -> ShelfmarkHTTPResponse {
        if let cookie = request.value(forHTTPHeaderField: "Cookie") { lock.withLock { _cookieHeaders.append(cookie) } }
        switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
        case ("GET", "/api/auth/check"):
            return Self.json(200, ["auth_mode": "cwa", "auth_required": true, "authenticated": false, "is_admin": false])
        case ("POST", "/api/auth/login"):
            let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
            let user = body["username"] as? String ?? "", pass = body["password"] as? String ?? ""
            lock.withLock { _logins.append(["username": user, "password": pass]) }
            return user == username && pass == password
                ? Self.json(200, ["success": true]) : Self.json(401, ["error": "Invalid username or password."])
        default:
            return try await inner.send(request)
        }
    }

    static func json(_ status: Int, _ object: [String: Any]) -> ShelfmarkHTTPResponse {
        ShelfmarkHTTPResponse(statusCode: status, headers: ["Content-Type": "application/json"],
                              body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}

@Suite("Shelfmark with Calibre-Web sign-in")
@MainActor
struct ShelfmarkLibrarySignInTests {
    @Test func adviceOffersTheLibrarySignInOnlyForCWAModeWithAPassword() {
        let cwa = ShelfmarkSignInAdvice.make(authMode: .cwa, libraryUsername: "editor")
        #expect(cwa.suggestedMethod == .libraryAccount)
        #expect(cwa.offeredMethods.first == .libraryAccount)
        #expect(cwa.note?.contains("editor") == true)
        let noPassword = ShelfmarkSignInAdvice.make(authMode: .cwa, libraryUsername: nil)
        #expect(noPassword.suggestedMethod == .password && !noPassword.offeredMethods.contains(.libraryAccount))
        let builtin = ShelfmarkSignInAdvice.make(authMode: .builtin, libraryUsername: "editor")
        #expect(builtin.suggestedMethod == nil && !builtin.offeredMethods.contains(.libraryAccount))
        let oidc = ShelfmarkSignInAdvice.make(authMode: .oidc, libraryUsername: "editor")
        #expect(oidc.suggestedMethod == .apiKey && oidc.offeredMethods == [.apiKey])
        let unknown = ShelfmarkSignInAdvice.make(authMode: nil, libraryUsername: "editor")
        #expect(unknown.suggestedMethod == nil && unknown.note == nil)
    }

    @Test func libraryMethodStoresNoSecretAndUsesTheLibraryCredentials() throws {
        let connection = StoredShelfmarkConnection(serverURL: "https://s.example", method: .libraryAccount)
        let data = try JSONEncoder().encode(connection)
        #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
        let configuration = try connection.configuration(libraryCredentials: Credentials(username: "editor", password: "secret"))
        #expect(configuration.auth == .password(username: "editor", password: "secret"))
        #expect(throws: ShelfmarkConnectionError.noLibraryPassword) { try connection.configuration(libraryCredentials: nil) }
        #expect(throws: ShelfmarkConnectionError.noLibraryPassword) {
            try connection.configuration(libraryCredentials: Credentials(username: "editor", password: ""))
        }
    }

    @Test func signsInWithTheLibraryAccountAndPicksUpANewPassword() async throws {
        let transport = CWAModeShelfmarkTransport(username: "editor", password: "first")
        let store = InMemoryShelfmarkConnectionStore(StoredShelfmarkConnection(serverURL: "https://s.example", method: .libraryAccount))
        let center = ShelfmarkCenter(store: store, makeTransport: { transport }, navigator: AppNavigator(),
                                     defaults: freshDefaults(), bridge: FakeShelfmarkBridge(bookID: nil), clock: ManualShelfmarkClock())
        var password = "first"
        center.libraryCredentials = { Credentials(username: "editor", password: password) }
        #expect(await center.detectAuthMode(serverURL: "https://s.example", headers: []) == .cwa)
        center.start()
        await waitUntil { center.state != .connecting && center.state != .disconnected }
        #expect(center.state == .connected)
        #expect(transport.logins == [["username": "editor", "password": "first"]])
        // The library password changes (signed in again): a new client signs in with it.
        password = "second"
        center.libraryCredentialsChanged()
        await waitUntil { transport.logins.count == 2 }
        #expect(transport.logins.last == ["username": "editor", "password": "second"])
        #expect(transport.cookieHeaders.isEmpty, "no CWA cookie is ever sent to Shelfmark")
        #expect(try store.load()?.password == "", "nothing was copied into the Shelfmark item")
    }

    @Test func libraryMethodWithoutAPasswordStaysConfiguredAndExplains() async throws {
        let transport = CWAModeShelfmarkTransport(username: "editor", password: "x")
        let store = InMemoryShelfmarkConnectionStore(StoredShelfmarkConnection(serverURL: "https://s.example", method: .libraryAccount))
        let center = ShelfmarkCenter(store: store, makeTransport: { transport }, navigator: AppNavigator(),
                                     defaults: freshDefaults(), bridge: FakeShelfmarkBridge(bookID: nil), clock: ManualShelfmarkClock())
        center.start()
        #expect(center.isConfigured)
        guard case .unavailable(let message) = center.state else { Issue.record("expected unavailable"); return }
        #expect(message.contains("no saved password"))
        #expect(transport.logins.isEmpty)
    }
}

// MARK: - Several addresses

/// Hosts in front of the CWA-mode fake: some down, one a different Shelfmark account.
final class MultiHostShelfmarkTransport: ShelfmarkTransport, @unchecked Sendable {
    let inner = CWAModeShelfmarkTransport(username: "editor", password: "pw")
    private let lock = NSLock()
    private var _down: Set<String> = []
    private var _hosts: [String] = []
    var down: Set<String> {
        get { lock.withLock { _down } }
        set { lock.withLock { _down = newValue } }
    }
    var hosts: [String] { lock.withLock { _hosts } }

    func clearCookies() async {}

    func send(_ request: URLRequest) async throws -> ShelfmarkHTTPResponse {
        let host = request.url?.host() ?? ""
        if down.contains(host) { throw URLError(.cannotConnectToHost) }
        lock.withLock { _hosts.append(host) }
        if host == "elsewhere.example", request.url?.path == "/api/auth/check" {
            return CWAModeShelfmarkTransport.json(200, ["auth_mode": "builtin", "auth_required": true, "authenticated": false, "is_admin": false])
        }
        return try await inner.send(request)
    }
}

@Suite("Shelfmark with several addresses")
@MainActor
struct ShelfmarkAddressTests {
    @Test func olderItemsDecodeAndKeepOneAddress() throws {
        let legacy = Data(#"{"serverURL":"https://s.example","method":"apiKey","apiKey":"k","apiKeyHeader":"bearer","username":"","password":"","customHeaders":[]}"#.utf8)
        let connection = try JSONDecoder().decode(StoredShelfmarkConnection.self, from: legacy)
        #expect(connection.addresses.map(\.url) == ["https://s.example"])
        #expect(connection.alternates.isEmpty)
    }

    @Test func theFirstAnsweringAddressOfTheSameShelfmarkIsUsed() async throws {
        let transport = MultiHostShelfmarkTransport()
        transport.down = ["tailnet.example"]
        var connection = StoredShelfmarkConnection(serverURL: "https://tailnet.example", method: .libraryAccount)
        let elsewhere = ServerAddress(url: "https://elsewhere.example", label: "Wrong")
        let lan = ServerAddress(url: "https://lan.example", label: "Home")
        connection.alternates = [elsewhere, lan]
        connection.identity = ShelfmarkServerIdentity(version: ShelfmarkAccountInfo.testedVersion, authMode: "cwa", username: "requester") // the stub's user
        let store = InMemoryShelfmarkConnectionStore(connection)
        let center = ShelfmarkCenter(store: store, makeTransport: { transport }, navigator: AppNavigator(),
                                     defaults: freshDefaults(), bridge: FakeShelfmarkBridge(bookID: nil), clock: ManualShelfmarkClock())
        center.libraryCredentials = { Credentials(username: "editor", password: "pw") }
        center.start()
        await waitUntil { center.state == .connected || { if case .unavailable = center.state { true } else { false } }() }
        #expect(center.state == .connected)
        #expect(center.activeAddress == lan)
        #expect(center.addressNotes[elsewhere.id]?.contains("Another Shelfmark") == true)
        #expect(center.client?.configuration.baseURL.host() == "lan.example")

        // Back on the first address's network: the next choice returns to it.
        transport.down = []
        await center.connectToBestAddress()
        #expect(center.activeAddress?.url == "https://tailnet.example")
    }
}

// MARK: - Search and library matching

@Suite("Shelfmark search")
@MainActor
struct ShelfmarkSearchTests {
    @Test func matcherUsesISBNThenTitleAndAuthor() throws {
        let matcher = ShelfmarkLibraryMatcher(store: try libraryStore())
        var pride = ShelfmarkBook(provider: "openlibrary", providerID: "x", title: "A Different Title", authors: ["Someone"])
        pride.isbn13 = "9780141439518"
        #expect(matcher.libraryBookID(for: pride) == 1342, "ISBN wins even when the title differs")
        #expect(matcher.libraryBookID(for: frankenstein) == 84, "title and author")
        let other = ShelfmarkBook(provider: "openlibrary", providerID: "y", title: "Frankenstein", authors: ["Someone Else"])
        #expect(matcher.libraryBookID(for: other) == nil, "same title, different author")
    }

    @Test func resultsAreMarkedInLibrary() async throws {
        let (center, _) = makeCenter()
        try await connect(center)
        let model = ShelfmarkSearchModel(client: try #require(center.client), store: try libraryStore())
        model.run(ShelfmarkSearchRequest(text: "frankenstein"))
        await waitUntil { model.phase == .loaded }
        let result = try #require(model.results.first)
        #expect(result.book.title == "Frankenstein")
        #expect(result.isInLibrary && result.libraryBookID == 84)

        model.run(ShelfmarkSearchRequest(text: "companion"))
        await waitUntil { model.phase == .loaded }
        #expect(model.results.map(\.isInLibrary) == [false])
    }

    @Test func unknownISBNFallsBackToTitleAndAuthor() async throws {
        let (center, _) = makeCenter()
        try await connect(center)
        let model = ShelfmarkSearchModel(client: try #require(center.client), store: try libraryStore())
        model.run(.wanted(isbn: "9780000000019", title: "Pride and Prejudice", authors: "Jane Austen"))
        await waitUntil { model.phase == .loaded }
        #expect(model.results.map(\.book.title) == ["Pride and Prejudice"])
        #expect(model.results.first?.libraryBookID == 1342)
        #expect(model.text == "Pride and Prejudice Jane Austen")
    }

    @Test func wantedSearchesWithoutISBNUseTitleAndAuthor() {
        let request = ShelfmarkSearchRequest.wanted(isbn: nil, title: "Emma", authors: "Jane Austen")
        #expect(request.text == "Emma Jane Austen" && request.fallbackTitle == nil)
    }
}

// MARK: - Acquire, downloads and the hand-off

@Suite("Shelfmark downloads and hand-off", .serialized)
@MainActor
struct ShelfmarkFlowTests {
    @Test func pollsOnlyWhileVisibleOrInFlightAndPausesInBackground() async throws {
        let clock = ManualShelfmarkClock()
        let (center, _) = makeCenter(clock: clock)
        try await connect(center)
        let downloads = center.downloads
        #expect(!downloads.isPolling, "nothing visible and nothing in flight")

        downloads.viewAppeared()
        #expect(downloads.isPolling)
        await waitUntil { clock.pendingCount == 1 }
        #expect(downloads.activity != nil)

        downloads.setForeground(false)
        #expect(!downloads.isPolling, "paused in the background")
        downloads.setForeground(true)
        #expect(downloads.isPolling)

        downloads.viewDisappeared()
        #expect(!downloads.isPolling)
    }

    @Test func backoffGrowsWhileNothingChanges() async throws {
        let clock = ManualShelfmarkClock()
        let (center, _) = makeCenter(clock: clock)
        try await connect(center)
        center.downloads.viewAppeared()
        defer { center.downloads.viewDisappeared() }
        for _ in 0..<4 {
            await waitUntil { clock.pendingCount == 1 }
            clock.advance()
        }
        await waitUntil { clock.pendingCount == 1 }
        // First poll changes (nothing → snapshot); then 2 → 3 → 4.5 → 6.75 while unchanged.
        #expect(clock.sleeps.prefix(5) == [2, 3, 4.5, 6.75, 10.125])
    }

    @Test func queuedDownloadIsFollowedToTheLibrary() async throws {
        let clock = ManualShelfmarkClock()
        let bridge = FakeShelfmarkBridge(bookID: 84, foundAfter: 1, attention: true)
        let navigator = AppNavigator()
        let (center, _) = makeCenter(bridge: bridge, clock: clock, navigator: navigator)
        try await connect(center)
        let client = try #require(center.client)
        let results = try await client.releases(ShelfmarkReleaseQuery(book: frankenstein))
        let ordered = center.arrangement.sorted(results.releases, by: .recommended)
        let release = try #require(ordered.first)
        #expect(release.format == "epub", "EPUB first")

        let outcome = try await ShelfmarkAcquirer.acquire(release: release, book: frankenstein, note: nil, center: center)
        #expect(outcome == .queued(taskID: release.sourceID))
        #expect(center.downloads.isWatched(release.sourceID))
        #expect(center.downloads.isPolling, "polls while a download this device started is in flight, with no screen open")

        // queued → 40% → 80% → complete, one step per poll.
        for _ in 0..<6 where center.handoff.current == nil {
            await waitUntil { clock.pendingCount >= 1 }
            clock.advance()
        }
        await waitUntil { center.handoff.current != nil }
        // The hand-off's bounded poll sleeps on the same clock.
        for _ in 0..<5 {
            if case .arrived = center.handoff.current?.kind { break }
            clock.advance()
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
        await waitUntil { if case .arrived = center.handoff.current?.kind { true } else { false } }
        let notice = try #require(center.handoff.current)
        #expect(notice.kind == .arrived(bookID: 84, needsAttention: true))
        #expect(notice.title == "Frankenstein")
        #expect(navigator.highlightedBook == 84, "Recently Added highlights it")
        #expect(bridge.syncs >= 1)
        #expect(bridge.lookups.first?.since != nil, "only a new arrival counts")
        #expect(!center.downloads.isWatched(release.sourceID), "completed downloads are no longer watched")
        await waitUntil { !center.downloads.isPolling }

        center.handoff.openBook(notice)
        #expect(navigator.pendingBook == 84)
        #expect(center.handoff.current == nil)
    }

    @Test func handoffGivesUpWithAClearMessageAfterTheConfiguredTime() async throws {
        let clock = InstantShelfmarkClock()
        let bridge = FakeShelfmarkBridge(bookID: nil)
        let (center, _) = makeCenter(bridge: bridge, clock: clock)
        let start = clock.now
        center.handoff.giveUpMinutes = 15
        center.handoff.begin(watchedDownload(at: start))
        #expect(center.handoff.current?.kind == .waitingForImport)
        #expect(center.handoff.importState(taskID: "t")?.state == .waiting, "the Downloads row shows it as waiting")
        await waitUntil { center.handoff.current?.kind == .gaveUp(minutes: 15) }
        #expect(clock.now.timeIntervalSince(start) == 15 * 60, "stops on the deadline, measured in minutes")
        #expect(bridge.syncs > 5 && bridge.syncs < 15, "backs off: \(bridge.syncs) checks")
        #expect(center.handoff.importState(taskID: "t")?.state == .gaveUp)

        // Check Again: a fresh watch with a new deadline.
        let checksBefore = bridge.syncs
        center.handoff.checkAgain("t")
        #expect(center.handoff.current?.kind == .waitingForImport)
        await waitUntil { center.handoff.current?.kind == .gaveUp(minutes: 15) }
        #expect(bridge.syncs > checksBefore)
        #expect(clock.now.timeIntervalSince(start) == 30 * 60)
    }

    @Test func handoffPausesInTheBackgroundAndResumesInTheForeground() async throws {
        let clock = ManualShelfmarkClock()
        let bridge = FakeShelfmarkBridge(bookID: 84, foundAfter: 3)
        let (center, _) = makeCenter(bridge: bridge, clock: clock)
        let handoff = center.handoff
        handoff.begin(watchedDownload(at: clock.now))
        await waitUntil { clock.pendingCount == 1 }
        #expect(bridge.syncs == 1, "the first check is immediate")
        #expect(clock.sleeps.last == 20)

        handoff.setForeground(false)
        await waitUntil { clock.pendingCount == 0 }
        clock.move(by: 600)
        try await Task.sleep(for: .milliseconds(50))
        #expect(bridge.syncs == 1, "nothing runs in the background")

        handoff.setForeground(true)
        await waitUntil { bridge.syncs == 2 && clock.pendingCount == 1 }
        #expect(clock.sleeps.last == 32, "the overdue check ran at once, then the schedule continued")
        clock.advance()
        await waitUntil { if case .arrived = handoff.current?.kind { true } else { false } }
        #expect(handoff.current?.kind == .arrived(bookID: 84, needsAttention: false))
    }

    @Test func handoffSurvivesARelaunch() async throws {
        let clock = ManualShelfmarkClock()
        let defaults = freshDefaults()
        let navigator = AppNavigator()
        let first = ShelfmarkHandoff(bridge: FakeShelfmarkBridge(bookID: nil), navigator: navigator, clock: clock, defaults: defaults)
        first.giveUpMinutes = 30
        first.begin(watchedDownload(at: clock.now))
        await waitUntil { clock.pendingCount == 1 }
        first.setForeground(false) // the app is suspended, then terminated
        await waitUntil { clock.pendingCount == 0 }

        let bridge = FakeShelfmarkBridge(bookID: 84)
        let relaunched = ShelfmarkHandoff(bridge: bridge, navigator: navigator, clock: clock, defaults: defaults)
        #expect(relaunched.current?.kind == .waitingForImport, "the item is still shown after the relaunch")
        #expect(relaunched.giveUpMinutes == 30)
        await waitUntil { clock.pendingCount == 1 }
        clock.advance()
        await waitUntil { if case .arrived = relaunched.current?.kind { true } else { false } }
        #expect(navigator.highlightedBook == 84)
        #expect(bridge.lookups.first?.since != nil, "the arrival rule survived too")
    }

    @Test func anyLibrarySyncResolvesAWaitingDownload() async throws {
        let clock = ManualShelfmarkClock()
        let bridge = FakeShelfmarkBridge(bookID: 84, foundAfter: 2)
        let (center, _) = makeCenter(bridge: bridge, clock: clock)
        let handoff = center.handoff
        handoff.begin(watchedDownload(at: clock.now))
        await waitUntil { clock.pendingCount == 1 }
        // Hiding the notice keeps the watch.
        handoff.dismiss("t")
        #expect(handoff.current == nil)
        #expect(handoff.importState(taskID: "t")?.state == .waiting)

        await handoff.libraryDidSync()
        #expect(handoff.current?.kind == .arrived(bookID: 84, needsAttention: false), "brought back when it arrives")
        #expect(bridge.syncs == 1, "found by the app's own sync: no extra sync")
        #expect(handoff.watch.waiting.isEmpty)
        await waitUntil { clock.pendingCount == 0 }
    }

    @Test func failedDownloadPostsTheReason() async throws {
        let (center, _) = makeCenter()
        let task = ShelfmarkDownload(json: ShelfmarkJSONObject(.object([
            "id": .string("t"), "title": .string("Frankenstein"), "status": .string("error"),
            "status_message": .string("No working mirror"),
        ])))
        #expect(task.state == .error)
        let watched = WatchedShelfmarkDownload(taskID: "t", title: "Frankenstein", authors: "", isbns: [], source: "direct_download",
                                               format: nil, startedAt: Date())
        center.handoff.handle(.failed(task), for: watched)
        #expect(center.handoff.current?.kind == .failed("No working mirror"))
        center.handoff.dismiss(try #require(center.handoff.current).id)
        #expect(center.handoff.current == nil)
    }

    @Test func requesterGetsARequestNotADownload() async throws {
        let (center, _) = makeCenter(requester: true)
        try await connect(center)
        let outcome = try await ShelfmarkAcquirer.acquire(release: nil, book: frankenstein, note: "please", center: center)
        guard case .requested(let record, let policy) = outcome else {
            Issue.record("expected a request, got \(outcome)")
            return
        }
        #expect(!policy)
        #expect(record.title == "Frankenstein" && record.status == .pending && record.level == .book)
        #expect(outcome.message.contains("An admin will review it"))
        let mine = try await try #require(center.client).myRequests()
        #expect(mine.map(\.title) == ["Frankenstein"])
    }
}

// MARK: - Integrations

@Suite("Shelfmark integrations", .serialized)
@MainActor
struct ShelfmarkIntegrationTests {
    @Test func deepLinksParseAndRoundTrip() throws {
        #expect(DeepLink(URL(string: "colophon://shelfmark")!) == .shelfmarkSearch(nil))
        #expect(DeepLink(URL(string: "colophon://shelfmark/search?q=Mary%20Shelley")!) == .shelfmarkSearch("Mary Shelley"))
        #expect(DeepLink(URL(string: "colophon://shelfmark/search?q=%20%20")!) == .shelfmarkSearch(nil))
        #expect(DeepLink(URL(string: "colophon://shelfmark/other")!) == nil)
        let link = DeepLink.shelfmarkSearch("Frankenstein 1818")
        #expect(DeepLink(link.url) == link)
    }

    @Test func wishlistFinderIsRegisteredOnlyWhileConnected() async throws {
        let stub = ShelfmarkStubServer(requester: false, latency: .zero)
        var dependencies = AppDependencies(accountStore: InMemoryAccountStore(), libraryStore: try LibraryStore.inMemory(),
                                           rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
                                           transport: FakeServerTransport())
        dependencies.shelfmarkConnections = InMemoryShelfmarkConnectionStore(stub.connection)
        dependencies.makeShelfmarkTransport = { stub }
        let app = AppModel(dependencies: dependencies)
        app.startShelfmark()
        defer { WishlistFinders.shared.unregister(id: ShelfmarkWishlistFinder.finderID) }
        let finder = try #require(WishlistFinders.shared.finders.first { $0.id == ShelfmarkWishlistFinder.finderID })
        #expect(finder.title == "Find in Shelfmark")

        await finder.find(WishlistQuery(isbn: try ISBN("9780141439518"), title: "Pride and Prejudice", authors: "Jane Austen"))
        #expect(app.navigator.destination == .shelfmark)
        #expect(app.shelfmark.pendingSearch == .wanted(isbn: "9780141439518", title: "Pride and Prejudice", authors: "Jane Austen"))

        await app.removeShelfmark()
        #expect(!WishlistFinders.shared.finders.contains { $0.id == ShelfmarkWishlistFinder.finderID })
        #expect(app.openShelfmark(.shelfmarkSearch("x")), "the link is handled")
        #expect(app.navigator.destination == .settings, "and leads to Settings to connect")
    }

    @Test func scanOffersFindersOnlyForBooksNotInTheLibrary() async throws {
        let store = try libraryStore()
        let model = ISBNLookupModel(service: {
            var service = ISBNLookupService.live(store: store, fetch: nil)
            service.lookup = { _ in [] }
            return service
        }())
        #expect(model.scanned("9780141439518"))
        await waitUntil { !model.isSearching }
        #expect(!model.libraryBooks.isEmpty)
        #expect(!model.offersFinders, "Pride and Prejudice is in the library")

        #expect(model.scanned("9780000000019"))
        await waitUntil { !model.isSearching }
        #expect(model.offersFinders)
    }
}
#endif
