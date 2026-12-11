import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

/// A server behind a gateway that signs in with cookies only (a web-page sign-in): the session is
/// whatever cookies the app stored; when the gateway's session ends, every request is sent to the
/// gateway's sign-in host. Records what the app sent.
final class WebSessionTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var jar: [HTTPCookie] = []
    private var _paths: [String] = []
    private var _gatewayExpired = false
    private var _accountName = "editor"

    var paths: [String] { lock.withLock { _paths } }
    var cookieNames: Set<String> { lock.withLock { Set(jar.map(\.name)) } }
    var gatewayExpired: Bool {
        get { lock.withLock { _gatewayExpired } }
        set { lock.withLock { _gatewayExpired = newValue } }
    }

    static func cookie(_ name: String, _ value: String, domain: String = "books.example.test") -> HTTPCookie {
        HTTPCookie(properties: [.domain: domain, .path: "/", .name: name, .value: value])!
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let url = request.url ?? URL(fileURLWithPath: "/")
        func html(_ body: String, status: Int = 200) -> HTTPResponse {
            HTTPResponse(statusCode: status, headers: ["Content-Type": "text/html"], body: Data(body.utf8), url: url)
        }
        return lock.withLock {
            _paths.append(url.path)
            if _gatewayExpired || !jar.contains(where: { $0.name == "gw_session" }) {
                return HTTPResponse(statusCode: 302, headers: ["Location": "https://sso.example.test/?rd=\(url.absoluteString)"], url: url)
            }
            if url.path == "/health" {
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"],
                                    body: Data(#"{"status": "ok", "version": "CWA/v4.0.8"}"#.utf8), url: url)
            }
            guard jar.contains(where: { $0.name == "session" && $0.value == "good" }) else {
                return HTTPResponse(statusCode: 302, headers: ["Location": "/login?next=\(url.path)"], url: url)
            }
            switch url.path {
            case "/me":
                // Like every CWA layout page, /me carries the sidebar's shelves.
                return html(#"<a id="top_user" href="/me"><span class="hidden-sm">\#(_accountName)</span></a><input name="csrf_token" value="t"><script>window.cwaUserData = {};</script><a href="/shelf/4" title="To Read (1)">To Read <span>(1)</span></a>"#)
            case "/ajax/listbooks":
                let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "offset" }?.value.flatMap(Int.init) ?? 0
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"],
                                    body: offset == 0 ? FakeServerTransport.listing : Data(#"{"total": 3, "totalNotFiltered": 3, "rows": []}"#.utf8), url: url)
            case "/":
                return html(#"<a href="/shelf/4">To Read <span>(1)</span></a>"#)
            case "/shelf/4":
                return html(#"<div class="discover"><a href="/book/2">Pride and Prejudice</a></div>"#)
            case let path where path.hasPrefix("/book/"):
                let id = path.dropFirst("/book/".count)
                return html(#"<button class="uuid-copy" data-uuid="u\#(id)"></button><div class="formats"><a href="/download/\#(id)/epub/\#(id).epub">EPUB (2.0 KiB)</a></div>"#)
            default:
                return html("<title>404</title>", status: 404)
            }
        }
    }

    func clearCookies() async { lock.withLock { jar = [] } }

    func addCookies(_ cookies: [HTTPCookie]) async {
        lock.withLock {
            for cookie in cookies {
                jar.removeAll { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }
                jar.append(cookie)
            }
        }
    }

    func cookies(forHost host: String) async -> [HTTPCookie] {
        lock.withLock { jar.filter { URLSessionTransport.cookie($0, appliesTo: host) } }
    }
}

@MainActor
@Suite("sign-in methods in the app")
struct SignInMethodAppTests {
    let address = ServerAddress(url: "https://books.example.test")

    func browserAccount() -> StoredAccount {
        var account = StoredAccount(addresses: [address], username: "editor", password: "")
        account.signIn = .browser
        account.browserCookies = [StoredCookie(WebSessionTransport.cookie("session", "good")),
                                  StoredCookie(WebSessionTransport.cookie("gw_session", "g", domain: ".example.test"))]
        return account
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: Stored profile

    @Test func earlierProfilesSignInWithTheirPasswordAndOthersKeepNone() throws {
        let legacy = Data(#"{"serverURL":"https://books.example.test","username":"u","password":"p","customHeaders":[]}"#.utf8)
        let old = try JSONDecoder().decode(StoredAccount.self, from: legacy)
        #expect(old.signIn == .password)
        #expect(old.browserCookies.isEmpty)

        let account = browserAccount()
        let again = try JSONDecoder().decode(StoredAccount.self, from: try JSONEncoder().encode(account))
        #expect(again == account)
        #expect(again.password.isEmpty, "a web-page sign-in stores no password")
        let restored = try #require(again.browserCookies.first { $0.name == "gw_session" }?.cookie)
        #expect(restored.domain == ".example.test")
        #expect(restored.isSessionOnly, "kept as the server set it")
    }

    @Test func onlyAPasswordProfileOffersCredentials() async throws {
        let store = InMemoryAccountStore(browserAccount())
        #expect(await StoredCredentialProvider(store: store).credentials() == nil)
        var headers = StoredAccount(addresses: [address], username: "editor", password: "")
        headers.signIn = .headers
        try store.save(headers)
        #expect(await StoredCredentialProvider(store: store).credentials() == nil)
        try store.save(StoredAccount(addresses: [address], username: "editor", password: "secret"))
        #expect(await StoredCredentialProvider(store: store).credentials()?.password == "secret")
        #expect(SignInMethod.browser.basicPolicy == .unavailable)
        #expect(SignInMethod.headers.basicPolicy == .headers)
    }

    // MARK: Sync with a web-page session

    @Test func aWebSessionSyncsWithItsCookiesAndAsksToSignInAgainWhenItEnds() async throws {
        let transport = WebSessionTransport()
        let accounts = InMemoryAccountStore(browserAccount())
        let app = AppModel(dependencies: AppDependencies(
            accountStore: accounts, libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)), transport: transport
        ))
        await app.start(resetFirst: false)
        #expect(transport.cookieNames == ["session", "gw_session"], "the stored cookies came back after the relaunch")
        try await waitUntil { app.route == .main && !app.isSyncing }
        #expect(try app.store.totalBookCount() == 3)
        let detail = try #require(try app.store.bookDetail(id: 2))
        #expect(detail.formats.map(\.format) == ["EPUB"], "formats from the book page")
        #expect(try app.store.shelves().map(\.name) == ["To Read"], "shelves from the sidebar")
        #expect(!transport.paths.contains { $0.hasPrefix("/opds") || $0.hasPrefix("/ajax/book/") }, "no HTTP Basic route")
        #expect(!transport.paths.contains("/login"), "never a login form")
        #expect(!app.needsWebSignIn)

        // The gateway ends its session: the next sync asks the user instead of failing silently.
        transport.gatewayExpired = true
        app.refresh()
        try await waitUntil { !app.isSyncing }
        #expect(app.needsWebSignIn)
        #expect(!transport.paths.contains("/login"))

        // Another account's session is refused.
        transport.gatewayExpired = false
        await app.renewWebSession(BrowserSignInResult(username: "someone", cookies: [WebSessionTransport.cookie("session", "other")]))
        #expect(app.needsWebSignIn)
        #expect(app.webSignInMessage?.contains("someone") == true)
        #expect(try accounts.load()?.browserCookies.contains { $0.value == "other" } == false)

        // Signing in again keeps the new cookies and syncs.
        let renewed = [WebSessionTransport.cookie("session", "good"), WebSessionTransport.cookie("gw_session", "g2", domain: ".example.test")]
        await app.renewWebSession(BrowserSignInResult(username: "Editor", cookies: renewed))
        #expect(!app.needsWebSignIn)
        #expect(try accounts.load()?.browserCookies.contains { $0.name == "gw_session" && $0.value == "g2" } == true)
        try await waitUntil { !app.isSyncing }
        guard case .idle = app.syncActivity else {
            Issue.record("sync after signing in again: \(app.syncActivity)")
            return
        }
    }

    @Test func theBrowserCheckKeepsTheCookiesOnlyWhenTheAppsOwnRequestIsSignedIn() async throws {
        let transport = WebSessionTransport()
        let app = AppModel(dependencies: AppDependencies(
            accountStore: InMemoryAccountStore(), libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)), transport: transport
        ))
        let configuration = try address.configuration()
        // What the sign-in sheet runs once the page shows CWA's account link.
        let client = app.dependencies.makeClient(configuration: configuration, credentials: nil, signIn: .browser)
        await client.session.adoptCookies([WebSessionTransport.cookie("gw_session", "g", domain: ".example.test")])
        await #expect(throws: CWAError.self) { _ = try await client.accountName() }
        await client.session.adoptCookies([WebSessionTransport.cookie("session", "good")])
        #expect(try await client.accountName() == "editor")
        #expect(!transport.paths.contains("/login"))
    }

    // MARK: Detection

    func probe(_ problem: AddressProbeResult.Problem?) -> AddressProbeResult {
        AddressProbeResult(answered: true, version: .tested, problem: problem, latency: 0.01)
    }

    @Test func theAddressTestSuggestsHowToSignIn() {
        let sso = AddressDiagnosis.report(address: "https://books.example.test", probe: probe(.redirectedElsewhere(host: "sso.example.test")),
                                          rootProbe: nil, signIn: nil)
        #expect(sso.suggestion?.method == .browser)
        #expect(sso.suggestion?.reason.contains("sso.example.test") == true)

        let refused = AddressDiagnosis.report(address: "https://books.example.test", probe: probe(.gatewayRefused(status: 401)),
                                              rootProbe: nil, signIn: nil)
        #expect(refused.suggestion?.method == .headers)

        let oauthOnly = LoginPageInfo(hasPasswordForm: false, standardLoginDisabled: true, oauthProviders: [.github])
        let off = AddressDiagnosis.report(address: "https://books.example.test", probe: probe(nil), rootProbe: nil,
                                          signIn: .passwordLoginOff(oauthOnly), loginPage: oauthOnly)
        #expect(off.suggestion?.method == .browser)
        #expect(off.suggestion?.reason.contains("GitHub") == true)

        let both = LoginPageInfo(hasPasswordForm: true, oauthProviders: [.generic], genericLoginLabel: "Log in with Authelia")
        let offered = AddressDiagnosis.report(address: "https://books.example.test", probe: probe(nil), rootProbe: nil,
                                              signIn: .signedIn(username: "editor", books: 3), loginPage: both)
        #expect(offered.isUsable, "the password works; the web page is only offered")
        #expect(offered.suggestion?.reason.contains("Log in with Authelia") == true)

        let plain = AddressDiagnosis.report(address: "https://books.example.test", probe: probe(nil), rootProbe: nil,
                                            signIn: .signedIn(username: "editor", books: 3), loginPage: LoginPageInfo(hasPasswordForm: true))
        #expect(plain.suggestion == nil)
    }

    /// Release plan 1.9, against real gateways: the gateway is named, a proxy's own password is
    /// recognised and filled in as a header, and a Kobo request stopped at the gateway says so.
    @Test func realGatewaysAreNamedAndAProxyPasswordIsSuggested() {
        let authelia = AddressDiagnosis.report(address: "https://books.example.test",
                                               probe: probe(.redirectedElsewhere(host: "auth.example.test", product: "Authelia")),
                                               rootProbe: nil, signIn: nil)
        #expect(authelia.suggestion?.method == .browser)
        #expect(authelia.suggestion?.reason.contains("Authelia") == true)
        #expect(authelia.lines.contains { $0.title == "Sent to a sign-in page" && ($0.detail ?? "").contains("auth.example.test") })

        let basic = AddressDiagnosis.report(address: "https://books.example.test", probe: probe(.proxyPassword(realm: "Books")),
                                            rootProbe: nil, signIn: nil)
        #expect(basic.suggestion?.method == .password)
        #expect(basic.suggestion?.reason.contains("Add Proxy Password") == true)
        #expect(basic.lines.contains { $0.title == "The proxy asks for a password" && ($0.detail ?? "").contains("Books") })
        #expect(!basic.isUsable)

        let header = HeaderRowsSection.proxyPasswordHeader(user: "reader", password: "s3cret:x")
        #expect(header.name == "Authorization")
        #expect(header.value == "Basic " + Data("reader:s3cret:x".utf8).base64EncodedString())

        #expect(KoboSyncError.gatewayMessage("auth.example.test").contains("/kobo/"))
    }

    @Test func aHeaderOnlyProfileIsCheckedOnTheAccountPage() async throws {
        final class HeaderGate: HTTPTransport, @unchecked Sendable {
            func send(_ request: URLRequest) async throws -> HTTPResponse {
                let url = request.url!
                guard request.value(forHTTPHeaderField: "X-Remote-User") == "editor" else {
                    return HTTPResponse(statusCode: 302, headers: ["Location": "/login"], url: url)
                }
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "text/html"],
                                    body: Data(#"<a id="top_user"><span>editor</span></a>"#.utf8), url: url)
            }
            func clearCookies() async {}
        }
        let app = AppModel(dependencies: AppDependencies(
            accountStore: InMemoryAccountStore(), libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(), transport: HeaderGate()
        ))
        let signedIn = try ServerConfiguration(serverURL: "https://books.example.test", customHeaders: [CustomHeader(name: "X-Remote-User", value: "editor")])
        #expect(try await app.dependencies.makeClient(configuration: signedIn, credentials: nil, signIn: .headers).accountName() == "editor")
        let wrong = try ServerConfiguration(serverURL: "https://books.example.test", customHeaders: [CustomHeader(name: "X-Remote-User", value: "x")])
        await #expect(throws: CWAError.self) {
            _ = try await app.dependencies.makeClient(configuration: wrong, credentials: nil, signIn: .headers).accountName()
        }
    }
}
