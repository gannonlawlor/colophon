import Foundation
import Testing
@testable import CWAClient

@Suite("session: login, expiry, CSRF, rate limit")
struct SessionTests {
    let server = FakeCWAServer()
    let config: ServerConfiguration

    init() throws {
        config = try ServerConfiguration(serverURL: "http://cwa.test")
    }

    func makeClient(
        credentials: Credentials? = Credentials(username: "editor", password: "secret"),
        limiter: LoginRateLimiter = LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10))
    ) -> CWAClient {
        CWAClient(session: CWASession(
            configuration: config, transport: server.transport,
            credentialProvider: StaticCredentialProvider(credentials), rateLimiter: limiter
        ))
    }

    @Test func explicitLoginFollowsTheFormFlow() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        #expect(server.loggedIn)
        #expect(server.transport.paths() == ["/login", "/login"])
        let post = try #require(server.transport.requests.last)
        let body = String(decoding: post.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("remember_me=on"))
        #expect(body.contains("csrf_token=token-1"))
        #expect(server.transport.cookieClears == 1, "a login starts from a clean cookie jar")
    }

    @Test func wrongPassword() async {
        let client = makeClient()
        await #expect(throws: CWAError.unauthorized(.invalidCredentials)) {
            try await client.login(Credentials(username: "editor", password: "nope"))
        }
    }

    @Test func serverRateLimit() async throws {
        server.mutate { $0.serverRateLimited = true }
        let limiter = LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10))
        let client = makeClient(limiter: limiter)
        do {
            try await client.login(Credentials(username: "editor", password: "secret"))
            Issue.record("expected rateLimited")
        } catch CWAError.rateLimited(let retryAfter) {
            #expect(retryAfter != nil)
        }
        // The server's answer blocks further attempts locally, without another POST.
        server.mutate { $0.serverRateLimited = false }
        await #expect(throws: CWAError.self) {
            try await client.login(Credentials(username: "editor", password: "secret"))
        }
        #expect(server.loginPostCount == 1)
    }

    @Test func localGuardRefusesBeforeSending() async throws {
        let limiter = LoginRateLimiter(limits: .init(perMinute: 2, perDay: 30))
        let client = makeClient(limiter: limiter)
        try await client.login(Credentials(username: "editor", password: "secret"))
        try await client.login(Credentials(username: "editor", password: "secret"))
        await #expect(throws: CWAError.self) {
            try await client.login(Credentials(username: "Editor", password: "secret"))
        }
        #expect(server.loginPostCount == 2, "the third attempt never reached the server")
    }

    @Test func expiredSessionReauthenticatesOnceSilently() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        server.expireSession()
        let page = try await client.listBooks(offset: 0)
        #expect(page.total == 0)
        #expect(server.loginPostCount == 2)
        #expect(server.transport.paths(method: "GET").suffix(3) == ["/ajax/listbooks", "/login", "/ajax/listbooks"])
    }

    @Test func noCredentialProviderSurfacesSessionExpired() async {
        let client = CWAClient(session: CWASession(configuration: config, transport: server.transport, credentialProvider: nil))
        await #expect(throws: CWAError.unauthorized(.sessionExpired)) {
            try await client.listBooks(offset: 0)
        }
        #expect(server.loginPostCount == 0)
    }

    @Test func rejectedSilentLoginIsNotRetried() async throws {
        let client = makeClient(credentials: Credentials(username: "editor", password: "changed"))
        await #expect(throws: CWAError.unauthorized(.invalidCredentials)) {
            try await client.listBooks(offset: 0)
        }
        await #expect(throws: CWAError.unauthorized(.sessionExpired)) {
            try await client.listBooks(offset: 0)
        }
        #expect(server.loginPostCount == 1, "a rejected password is not tried again silently")
    }

    @Test func concurrentExpiriesShareOneLogin() async throws {
        let client = makeClient()
        server.expireSession()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask { _ = try await client.listBooks(offset: 0) }
            }
            try await group.waitForAll()
        }
        #expect(server.loginPostCount == 1)
    }

    // MARK: Strong session protection: the session ends mid-flight

    @Test func aDropMidSyncRetriesTheReadOnceAfterOneSilentLogin() async throws {
        let limiter = LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10))
        let client = makeClient(limiter: limiter)
        try await client.login(Credentials(username: "editor", password: "secret"))
        server.mutate { $0.dropSessionOnRequest = ("/ajax/listbooks", 3) }
        for offset in stride(from: 0, to: 250, by: 50) { _ = try await client.listBooks(offset: offset) }
        #expect(server.loginPostCount == 2, "exactly one silent login")
        #expect(server.transport.paths().filter { $0 == "/ajax/listbooks" }.count == 6, "the dropped page was read again once")
        let budget = await limiter.budget(for: "editor")
        #expect(budget.usedToday == 2)
        #expect(budget.silentToday == 1)
        #expect(budget.remainingThisMinute == 8)
        #expect(!budget.silentReloginsAreFrequent)
        #expect(await client.session.silentRelogins == 1)
    }

    @Test func aWriteThatMeetsAnEndedSessionIsNotSentAgain() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        _ = try await client.session.currentCSRFToken()
        server.expireSession()
        await #expect(throws: CWAError.sessionRenewed) { try await client.toggleRead(bookID: 3) }
        #expect(server.loginPostCount == 2, "signed in again once")
        #expect(server.transport.paths(method: "POST").filter { $0 == "/ajax/toggleread/3" }.count == 1,
                "a toggle sent twice would undo itself")
        // The session is back: the next write goes through without another login.
        try await client.toggleRead(bookID: 3)
        #expect(server.loginPostCount == 2)
    }

    @Test func aWriteRefusedForItsTokenWhileTheSessionEndedIsNotReplayed() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        _ = try await client.session.currentCSRFToken()
        server.mutate { $0.csrf = "token-2"; $0.loggedIn = false }
        await #expect(throws: CWAError.sessionRenewed) { try await client.toggleRead(bookID: 3) }
        #expect(server.transport.paths(method: "POST").filter { $0 == "/ajax/toggleread/3" }.count == 1)
        #expect(server.loginPostCount == 2)
    }

    @Test func aPostThatOnlyReadsIsRetried() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        _ = try await client.session.currentCSRFToken()
        server.expireSession()
        let records = try await client.searchMetadata(query: "Emma")
        #expect(records.isEmpty)
        #expect(server.transport.paths(method: "POST").filter { $0 == "/metadata/search" }.count == 2)
        #expect(server.loginPostCount == 2)
    }

    @Test func aDropMidUploadRefusesWithoutResendingAndRetryWorks() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        _ = try await client.session.currentCSRFToken()
        server.mutate { $0.dropSessionOnRequest = ("/upload", 1) }
        let first = try await client.upload(Data("epub".utf8), filename: "a.epub", to: .newBook)
        #expect(first == .refused(UploadAnswer.sessionEnded))
        #expect(server.transport.paths(method: "POST").filter { $0 == "/upload" }.count == 1, "the file was not sent again")
        #expect(server.loginPostCount == 2)
        let retry = try await client.upload(Data("epub".utf8), filename: "a.epub", to: .newBook)
        #expect(retry == .accepted)
        #expect(server.loginPostCount == 2)
    }

    @Test func aBackgroundUploadRequestRenewsTheSessionFirst() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        server.expireSession()
        let request = try await client.uploadRequest(boundary: "b")
        #expect(request.value(forHTTPHeaderField: "X-CSRFToken") == "token-1")
        #expect(server.loginPostCount == 2)
        // A background upload that still met an ended session reads as "not sent, retry".
        let answer = UploadAnswer.parse(status: 302, body: Data(), redirectLocation: "/login?next=%2Fupload")
        #expect(answer == .refused(UploadAnswer.sessionEnded))
    }

    @Test func concurrentDropsOnReadsAndWritesShareOneLogin() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        _ = try await client.session.currentCSRFToken()
        server.expireSession()
        let outcomes = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for index in 0..<6 {
                group.addTask {
                    if index.isMultiple(of: 2) { return (try? await client.listBooks(offset: 0)) != nil }
                    do { try await client.toggleRead(bookID: index); return true } catch { return false }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(server.loginPostCount == 2, "one silent login for everything that found the session gone")
        #expect(outcomes.filter { $0 }.count >= 3, "every read succeeded")
        #expect(await client.session.silentRelogins == 1)
    }

    @Test func staleCSRFIsRefreshedOnce() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        let post = HTTPRequest(method: .post, path: "/ajax/editbooks/title", body: .form([FormField("pk", "2"), FormField("value", "x")]))
        _ = try await client.session.send(post)
        server.rotateCSRF("token-2")
        _ = try await client.session.send(post)
        let posts = server.transport.requests.filter { $0.url?.path == "/ajax/editbooks/title" }
        #expect(posts.map { $0.value(forHTTPHeaderField: "X-CSRFToken") } == ["token-1", "token-1", "token-2"])
        #expect(server.transport.paths().filter { $0 == "/me" }.count == 2)
    }

    @Test func serverInfoReadsVersionAndRoles() async throws {
        let client = makeClient()
        let info = try await client.serverInfo()
        #expect(info.version == .tested)
        #expect(info.permissions.canEdit)
        #expect(info.permissions.canUpload)
        #expect(!info.permissions.isAdmin)
        #expect(info.permissions.canDelete == nil)
    }

    @Test func logoutClearsCookies() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        await client.logout()
        #expect(!server.loggedIn)
        #expect(server.transport.cookieClears == 2)
    }

    @Test func networkErrorsAreTyped() async {
        let transport = StubTransport { _ in throw URLError(.notConnectedToInternet) }
        let client = CWAClient(session: CWASession(configuration: config, transport: transport, credentialProvider: nil))
        do {
            _ = try await client.serverVersion()
            Issue.record("expected a network error")
        } catch CWAError.network(let failure) {
            #expect(failure.isOffline)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func basicRoutesNeedCredentials() async {
        let client = CWAClient(session: CWASession(configuration: config, transport: server.transport, credentialProvider: nil))
        await #expect(throws: CWAError.unauthorized(.noCredentials)) {
            try await client.shelves()
        }
    }
}

@Suite("login rate limiter")
struct LoginRateLimiterTests {
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    @Test func perMinuteAndPerDay() async throws {
        let clock = Clock()
        let store = InMemoryLoginAttemptStore()
        let limiter = LoginRateLimiter(store: store, limits: .init(perMinute: 2, perDay: 3), now: { clock.now })
        try await limiter.acquire(for: "a")
        try await limiter.acquire(for: "A")
        await #expect(throws: CWAError.rateLimited(retryAfter: clock.now.addingTimeInterval(60))) {
            try await limiter.acquire(for: "a")
        }
        try await limiter.acquire(for: "someone-else")
        clock.now += 61
        try await limiter.acquire(for: "a")
        clock.now += 61
        await #expect(throws: CWAError.self) { try await limiter.acquire(for: "a") }
        clock.now += 86_400
        try await limiter.acquire(for: "a")
        #expect(await limiter.recentAttempts(for: "a").count == 1)
    }

    @Test func budgetCountsSilentLoginsAndNamesTheNextSlot() async throws {
        let clock = Clock()
        let limiter = LoginRateLimiter(limits: .init(perMinute: 2, perDay: 30), now: { clock.now })
        try await limiter.acquire(for: "a", kind: .silent)
        try await limiter.acquire(for: "a", kind: .silent)
        var budget = await limiter.budget(for: "A")
        #expect(budget.remainingThisMinute == 0)
        #expect(budget.remainingToday == 28)
        #expect(budget.nextAllowed == clock.now.addingTimeInterval(60))
        clock.now += 120
        try await limiter.acquire(for: "a", kind: .silent)
        try await limiter.acquire(for: "a")
        budget = await limiter.budget(for: "a")
        #expect(budget.nextAllowed == clock.now.addingTimeInterval(60))
        #expect(budget.silentToday == 3)
        #expect(budget.silentReloginsAreFrequent)
        clock.now += 86_401
        budget = await limiter.budget(for: "a")
        #expect(budget.usedToday == 0 && budget.nextAllowed == nil && !budget.silentReloginsAreFrequent)
    }

    @Test func attemptsSavedBeforeTheKindExistedStillDecode() throws {
        let old = Data(#"[{"username":"a","date":0}]"#.utf8)
        let attempts = try JSONDecoder().decode([LoginAttempt].self, from: old)
        #expect(attempts.first?.kind == .explicit)
    }

    @Test func persistsThroughTheStore() async throws {
        let store = InMemoryLoginAttemptStore()
        try await LoginRateLimiter(store: store, limits: .init(perMinute: 1, perDay: 5)).acquire(for: "a")
        await #expect(throws: CWAError.self) {
            try await LoginRateLimiter(store: store, limits: .init(perMinute: 1, perDay: 5)).acquire(for: "a")
        }
    }

    @Test func defaultsStayBelowTheServerLimits() {
        #expect(LoginRateLimiter.Limits.default.perMinute < 3)
        #expect(LoginRateLimiter.Limits.default.perDay < 40)
    }
}
