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
