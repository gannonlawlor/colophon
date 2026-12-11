import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

/// Several hosts in front of the app-level fake: some down, some serving another library.
final class MultiHostTransport: HTTPTransport, @unchecked Sendable {
    let inner = FakeServerTransport()
    private let lock = NSLock()
    private var _down: Set<String> = []
    private var _otherLibrary: Set<String> = []
    private var _signedOut: Set<String> = []
    private var _proxyError: Set<String> = []
    private var _hosts: [String] = []

    var down: Set<String> {
        get { lock.withLock { _down } }
        set { lock.withLock { _down = newValue } }
    }
    var otherLibrary: Set<String> {
        get { lock.withLock { _otherLibrary } }
        set { lock.withLock { _otherLibrary = newValue } }
    }
    /// Hosts where the app has no session (a web sign-in made at another host): every request but
    /// `/health` is sent to CWA's login page.
    var signedOut: Set<String> {
        get { lock.withLock { _signedOut } }
        set { lock.withLock { _signedOut = newValue } }
    }
    /// Hosts where a reverse proxy answers 502 for everything (the server behind it is down).
    var proxyError: Set<String> {
        get { lock.withLock { _proxyError } }
        set { lock.withLock { _proxyError = newValue } }
    }
    /// Hosts of the requests that went out (not the probes).
    var requestHosts: [String] { lock.withLock { _hosts } }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let host = request.url?.host() ?? ""
        if down.contains(host) { throw URLError(.cannotConnectToHost) }
        if request.url?.path != "/health" { lock.withLock { _hosts.append(host) } }
        if proxyError.contains(host), let url = request.url {
            return HTTPResponse(statusCode: 502, headers: ["Content-Type": "text/html"], body: Data("<h1>502 Bad Gateway</h1>".utf8), url: url)
        }
        if signedOut.contains(host), request.url?.path != "/health", let url = request.url {
            return HTTPResponse(statusCode: 302, headers: ["Location": "/login?next=\(url.path)"], url: url)
        }
        var response = try await inner.send(request)
        if otherLibrary.contains(host), request.url?.path == "/ajax/listbooks" {
            response.body = Data(String(decoding: response.body, as: UTF8.self)
                .replacingOccurrences(of: "\"uuid\": \"u", with: "\"uuid\": \"other-").utf8)
        }
        return response
    }

    func clearCookies() async { await inner.clearCookies() }
}

@MainActor
@Suite("addresses in the app")
struct AddressAppTests {
    let transport = MultiHostTransport()
    let primary = ServerAddress(url: "http://primary.test", label: "Tailscale")
    let lan = ServerAddress(url: "http://lan.test", label: "Home", headers: [CustomHeader(name: "X-Gate", value: "lan")])
    let other = ServerAddress(url: "http://other.test", label: "Someone else's")
    let defaults = UserDefaults(suiteName: "colophon.tests.\(UUID().uuidString)")!

    func coordinator() -> ConnectionCoordinator {
        let coordinator = ConnectionCoordinator(
            transport: transport, rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
            credentials: StaticCredentialProvider(Credentials(username: "editor", password: "secret")),
            sharedDefaults: defaults, probeTimeout: 1
        )
        coordinator.expectedVersion = { .tested }
        coordinator.knownBooks = { [1: "u1", 2: "u2", 3: "u3"] }
        return coordinator
    }

    // MARK: Migration

    @Test func theSingleURLOfEarlierVersionsBecomesTheFirstAddress() throws {
        let legacy = Data(#"{"serverURL":"https://books.example.test/calibre","username":"u","password":"p","customHeaders":[{"name":"X-A","value":"1"}]}"#.utf8)
        let account = try JSONDecoder().decode(StoredAccount.self, from: legacy)
        #expect(account.addresses.count == 1)
        #expect(account.primary.url == "https://books.example.test/calibre")
        #expect(account.primary.headers == [CustomHeader(name: "X-A", value: "1")])
        #expect(account.verifiedAddressIDs == [account.primary.id], "the address it signed in with is the library")
        #expect(account.cacheHost == "books.example.test", "cover caches keep their keys")

        let again = try JSONDecoder().decode(StoredAccount.self, from: try JSONEncoder().encode(account))
        #expect(again == account)
        let written = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(account)) as? [String: Any]
        #expect(written?["serverURL"] as? String == account.serverURL, "still readable by an older share extension")
    }

    @Test func theKeychainStoreKeepsSeveralAddresses() throws {
        let store = InMemoryAccountStore()
        let account = StoredAccount(addresses: [primary, lan], username: "u", password: "p")
        try store.save(account)
        #expect(try store.load()?.addresses == [primary, lan])
        #expect(try store.load()?.verifiedAddressIDs == [primary.id])
    }

    // MARK: Failover

    /// Release plan 1.9, seen with Authelia: a web-page profile signed in through a gateway
    /// address; that address stops answering and the direct address answers, but the web
    /// session's cookies belong to the gateway's host. The app asks for a sign-in at the direct
    /// address instead of reporting the server unreachable, and uses it only after the
    /// same-library check passes with the new session.
    @Test func aWebSignInProfileIsAskedToSignInAtAnAddressWithoutItsSession() async throws {
        transport.down = ["primary.test"]
        transport.signedOut = ["lan.test"]
        transport.inner.signInByWebPage() // the session made at the gateway address
        let coordinator = coordinator()
        var asked: [ServerAddress] = []
        coordinator.onSignInNeeded = { asked.append($0) }
        var account = StoredAccount(addresses: [primary, lan], username: "editor", password: "")
        account.signIn = .browser
        let endpoint = try coordinator.makeEndpoint(for: account)

        await coordinator.evaluate()
        #expect(asked == [lan], "a sign-in at the direct address is asked for")
        #expect(coordinator.signInAddress == lan)
        #expect(coordinator.statuses[lan.id] == .needsSignIn)
        #expect(AddressRow.note(for: coordinator.statuses[lan.id]) == "Answers, but needs its own sign-in")
        #expect(endpoint.configuration.baseURL.host() == "primary.test", "not used before the check")

        // The user signed in there: the check passes and the address is used.
        transport.signedOut = []
        await coordinator.evaluate()
        #expect(coordinator.activeAddress == lan)
        #expect(coordinator.signInAddress == nil)
        #expect(endpoint.configuration.baseURL.host() == "lan.test")
    }

    /// The gateway behind a reverse proxy stops (the proxy answers 502): a request's proxy error
    /// starts a round, and the next checked address is used. Rounds are at most one per 15 s.
    @Test func aProxyErrorAtTheActiveAddressSwitchesToTheNextOne() async throws {
        let coordinator = coordinator()
        let account = StoredAccount(addresses: [primary, lan], username: "editor", password: "secret",
                                    verifiedAddressIDs: [primary.id, lan.id])
        let endpoint = try coordinator.makeEndpoint(for: account)
        await coordinator.evaluate()
        #expect(coordinator.activeAddress == primary)

        transport.proxyError = ["primary.test"]
        let now = Date()
        coordinator.activeAddressAnsweredWithProxyError(now: now)
        try await waitUntil { coordinator.activeAddress == lan }
        #expect(endpoint.configuration.baseURL.host() == "lan.test")
        #expect(coordinator.statuses[primary.id] == .unusable(.notCWA("HTTP 502")))

        // Within 15 s nothing more starts (many failing requests, one round).
        transport.proxyError = []
        coordinator.activeAddressAnsweredWithProxyError(now: now.addingTimeInterval(5))
        try await Task.sleep(for: .milliseconds(200))
        #expect(coordinator.activeAddress == lan)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("timed out"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// A password profile signs in by itself at another address: no web sign-in is asked for.
    @Test func aPasswordProfileIsNeverAskedForAWebSignIn() async throws {
        transport.down = ["primary.test"]
        let coordinator = coordinator()
        var asked: [ServerAddress] = []
        coordinator.onSignInNeeded = { asked.append($0) }
        _ = try coordinator.makeEndpoint(for: StoredAccount(addresses: [primary, lan], username: "editor", password: "secret"))
        await coordinator.evaluate()
        #expect(asked.isEmpty)
        #expect(coordinator.activeAddress == lan)
    }

    @Test func whenTheFirstAddressIsDownTheNextVerifiedOneIsUsedWithItsHeaders() async throws {
        transport.down = ["primary.test"]
        let coordinator = coordinator()
        var saved: StoredAccount?
        coordinator.onAccountChanged = { saved = $0 }
        let account = StoredAccount(addresses: [primary, lan], username: "editor", password: "secret")
        let endpoint = try coordinator.makeEndpoint(for: account)
        #expect(endpoint.configuration.baseURL.host() == "primary.test")

        await coordinator.evaluate()
        #expect(coordinator.activeAddress == lan)
        #expect(!coordinator.isUsingPrimary)
        #expect(endpoint.configuration.baseURL.host() == "lan.test")
        #expect(endpoint.configuration.customHeaders == lan.headers)
        #expect(saved?.verifiedAddressIDs == [primary.id, lan.id], "checked once, remembered")
        #expect(ActiveAddressRecord.load(defaults: defaults) == lan.id, "the share extension starts there")
        #expect(coordinator.statuses[primary.id] == .unusable(.noAnswer(URLError(.cannotConnectToHost).localizedDescription)))

        // The network changes and the first address answers again: back to it, no new check.
        transport.down = []
        await coordinator.evaluate()
        #expect(coordinator.activeAddress == primary)
        #expect(coordinator.isUsingPrimary)
        #expect(transport.inner.logins == 1, "one sign-in for the check; the first address shares the cookie jar")
    }

    @Test func anAddressLeadingToAnotherLibraryIsNeverUsed() async throws {
        transport.down = ["primary.test"]
        transport.otherLibrary = ["other.test"]
        let coordinator = coordinator()
        let account = StoredAccount(addresses: [primary, other, lan], username: "editor", password: "secret")
        let endpoint = try coordinator.makeEndpoint(for: account)
        await coordinator.evaluate()
        #expect(coordinator.activeAddress == lan)
        guard case .differentLibrary = coordinator.statuses[other.id] else {
            Issue.record("expected another library, got \(String(describing: coordinator.statuses[other.id]))")
            return
        }
        #expect(endpoint.configuration.baseURL.host() == "lan.test")
        #expect(coordinator.account?.verifiedAddressIDs.contains(other.id) == false)
    }

    @Test func theReachabilityProbeIsAFailoverRound() async throws {
        transport.down = ["primary.test", "lan.test"]
        let coordinator = coordinator()
        let account = StoredAccount(addresses: [primary, lan], username: "editor", password: "secret",
                                    verifiedAddressIDs: [primary.id, lan.id])
        _ = try coordinator.makeEndpoint(for: account)
        #expect(await coordinator.probeForReachability() != nil, "nothing answers")
        transport.down = ["primary.test"]
        #expect(await coordinator.probeForReachability() == nil, "the second address answers")
        #expect(coordinator.activeAddress == lan)
    }

    @Test func aRelaunchStartsWithTheAddressThatWorkedLast() throws {
        let coordinator = coordinator()
        let account = StoredAccount(addresses: [primary, lan], username: "editor", password: "secret",
                                    verifiedAddressIDs: [primary.id, lan.id])
        ActiveAddressRecord.save(lan.id, defaults: defaults)
        #expect(try coordinator.makeEndpoint(for: account).configuration.baseURL.host() == "lan.test")
        // An unverified remembered address is not trusted.
        let unverified = StoredAccount(addresses: [primary, lan], username: "editor", password: "secret")
        #expect(try coordinator.makeEndpoint(for: unverified).configuration.baseURL.host() == "primary.test")
    }

    @Test func theAppSyncsThroughTheSecondAddressWhenTheFirstIsDown() async throws {
        transport.down = ["primary.test"]
        let accounts = InMemoryAccountStore()
        try accounts.save(StoredAccount(addresses: [primary, lan], username: "editor", password: "secret"))
        let dependencies = AppDependencies(
            accountStore: accounts, libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)), transport: transport
        )
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while (app.route != .main || app.isSyncing || (try? app.store.totalBookCount()) != 3), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try app.store.totalBookCount() == 3)
        #expect(app.connection.activeAddress == lan)
        #expect(try accounts.load()?.verifiedAddressIDs.contains(lan.id) == true)
        #expect(transport.requestHosts.allSatisfy { $0 == "lan.test" }, "nothing reached the first address")
    }

    /// The active address stops answering while the app runs (a proxy stopped): the failing sync
    /// starts a round, another address takes over, and the sync runs again there by itself.
    @Test func aSyncThatFailedBeforeASwitchRunsAgainAtTheNewAddress() async throws {
        let accounts = InMemoryAccountStore()
        try accounts.save(StoredAccount(addresses: [primary, lan], username: "editor", password: "secret",
                                        verifiedAddressIDs: [primary.id, lan.id]))
        let dependencies = AppDependencies(
            accountStore: accounts, libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)), transport: transport
        )
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        let clock = ContinuousClock()
        var deadline = clock.now + .seconds(10)
        while (app.route != .main || app.isSyncing || (try? app.store.totalBookCount()) != 3), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(app.connection.activeAddress == primary)

        transport.down = ["primary.test"]
        await app.syncNow()
        deadline = clock.now + .seconds(10)
        while !(app.connection.activeAddress == lan && app.syncActivity == .idle), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(app.connection.activeAddress == lan)
        #expect(app.syncActivity == .idle, "synced again at the new address")
        #expect(transport.requestHosts.last == "lan.test")
    }
}

@Suite("address test diagnostics")
struct AddressDiagnosisTests {
    func probe(_ problem: AddressProbeResult.Problem?, version: ServerVersion? = nil, answered: Bool = true) -> AddressProbeResult {
        AddressProbeResult(answered: answered, version: version, problem: problem, latency: 0.042)
    }

    @Test func aTailscaleNameThatDoesNotResolveSaysTailscale() {
        let report = AddressDiagnosis.report(address: "https://books.tail1234.ts.net", probe: probe(.nameNotFound, answered: false),
                                             rootProbe: nil, signIn: nil)
        #expect(report.lines.first?.title == "Name not found")
        #expect(report.lines.first?.detail?.contains("Turn Tailscale on") == true)
        #expect(!report.isUsable)
        let lan = AddressDiagnosis.report(address: "http://nas.local:8083", probe: probe(.nameNotFound, answered: false), rootProbe: nil, signIn: nil)
        #expect(lan.lines.first?.detail?.contains("Tailscale") == false)
        #expect(AddressDiagnosis.looksLikeTailscale("100.101.102.103"))
        #expect(!AddressDiagnosis.looksLikeTailscale("192.168.1.2"))
    }

    @Test func plainHTTPWordingMentionsTailscaleOnlyForTailscaleAddresses() {
        let lan = AddressDiagnosis.report(address: "http://192.168.1.20:8083", probe: probe(nil, version: .tested), rootProbe: nil, signIn: nil)
        let lanWarning = lan.lines.first { $0.title == "Plain HTTP" }
        #expect(lanWarning?.detail?.contains("travel unencrypted") == true)
        #expect(lanWarning?.detail?.contains("Tailscale") == false)
        let tailnet = AddressDiagnosis.report(address: "http://books.tail1234.ts.net:8083", probe: probe(nil, version: .tested), rootProbe: nil, signIn: nil)
        #expect(tailnet.lines.first { $0.title == "Plain HTTP" }?.detail?.contains("Tailscale encrypts") == true)
        let refused = AddressDiagnosis.report(address: "http://books.example.com", probe: probe(.plainHTTPNotAllowed, answered: false), rootProbe: nil, signIn: nil)
        #expect(refused.lines.first?.detail?.contains("Tailscale") == false)
    }

    @MainActor
    @Test func addressExamplesAreNeutral() {
        for text in [ConnectionViewModel.addressPlaceholder,
                     ConnectionViewModel.invalidAddressMessage, PlainHTTPExposure.privateNetwork.acceptanceText,
                     PlainHTTPExposure.internet.acceptanceText] {
            #expect(!text.contains("ts.net") && !text.contains("Tailscale"), "\(text)")
        }
        #expect(ConnectionViewModel.invalidAddressMessage.contains("http://192.168.1.20:8083"))
    }

    @Test func aDeniedLocalNetworkPrivilegeIsNamedWithWhereToTurnItOn() {
        // iOS reports it as no answer, as "offline" or (for .local names) as a failed lookup.
        for problem: AddressProbeResult.Problem in [.noAnswer("The request timed out."), .offline, .nameNotFound] {
            let report = AddressDiagnosis.report(address: "http://192.168.1.20:8083", probe: probe(problem, answered: false),
                                                 rootProbe: nil, signIn: nil, localNetwork: .denied)
            #expect(report.lines.count == 1)
            #expect(report.lines[0].kind == .failure)
            #expect(report.lines[0].title == "Local Network access is off")
            #expect(report.lines[0].detail?.contains("Settings → Privacy & Security → Local Network") == true)
            #expect(report.lines[0].detail?.contains("Nothing answered") == false)
        }
    }

    @Test func noAnswerFromALocalAddressMentionsLocalNetworkOnlyWhenUndecided() {
        let unknown = AddressDiagnosis.report(address: "http://192.168.1.20:8083", probe: probe(.noAnswer("timed out"), answered: false),
                                              rootProbe: nil, signIn: nil, localNetwork: .unknown)
        #expect(unknown.lines[0].title == "No answer")
        #expect(unknown.lines[0].detail?.contains("Nothing answered at 192.168.1.20") == true)
        #expect(unknown.lines[0].detail?.contains("Local Network is on for Colophon") == true)

        let notDenied = AddressDiagnosis.report(address: "http://192.168.1.20:8083", probe: probe(.noAnswer("timed out"), answered: false),
                                                rootProbe: nil, signIn: nil, localNetwork: .notDenied)
        #expect(notDenied.lines[0].detail?.contains("Local Network") == false)

        // Not on the local network: a public name, Tailscale (a VPN), this device.
        for address in ["https://books.example.com", "http://100.101.102.103:8083", "http://127.0.0.1:18083"] {
            let report = AddressDiagnosis.report(address: address, probe: probe(.noAnswer("timed out"), answered: false),
                                                 rootProbe: nil, signIn: nil)
            #expect(report.lines[0].detail?.contains("Local Network") == false, "\(address)")
        }
        // Without the check settled, "offline" for a local address suggests the privilege too.
        let offline = AddressDiagnosis.report(address: "http://nas.local:8083", probe: probe(.offline, answered: false),
                                              rootProbe: nil, signIn: nil)
        #expect(offline.lines[0].title == "This device is offline")
        #expect(offline.lines[0].detail?.contains("Local Network is on for Colophon") == true)
    }

    @Test func localNetworkAddressesAreRecognised() {
        for host in ["192.168.1.20", "10.0.0.5", "172.16.0.1", "172.31.255.1", "169.254.3.4", "nas.local", "nas", "[fe80::1]", "fd12::3"] {
            #expect(LocalNetworkAccess.mayBeLocal(host: host), "\(host)")
        }
        for host in ["books.example.com", "172.32.0.1", "8.8.8.8", "100.101.102.103", "books.tail1234.ts.net",
                     "127.0.0.1", "localhost", "[::1]", "2001:db8::1", ""] {
            #expect(!LocalNetworkAccess.mayBeLocal(host: host), "\(host)")
        }
    }

    @Test func theBannerNamesADeniedLocalNetworkPrivilege() {
        let denied = ServerUnavailableBanner.content(reason: .deviceOffline, localNetwork: .denied, serverMayBeLocal: true)
        #expect(denied.title == "Local Network access is off")
        #expect(denied.detail.contains("Settings → Privacy & Security → Local Network"))
        #expect(denied.showsRetry)

        let undecided = ServerUnavailableBanner.content(reason: .serverUnreachable("timed out"), localNetwork: .unknown, serverMayBeLocal: true)
        #expect(undecided.title == "Server unavailable")
        #expect(undecided.detail.contains("check that Local Network is on"))

        let remote = ServerUnavailableBanner.content(reason: .serverUnreachable("timed out"), localNetwork: .unknown, serverMayBeLocal: false)
        #expect(!remote.detail.contains("Local Network"))
        let offline = ServerUnavailableBanner.content(reason: .deviceOffline, localNetwork: .notDenied, serverMayBeLocal: true)
        #expect(offline.title == "You’re offline")
    }

    @Test func theCheckSkipsAddressesThatCannotBeLocal() async {
        #expect(await LocalNetworkAccess.check(URL(string: "http://127.0.0.1:9")!) == .unknown)
        #expect(await LocalNetworkAccess.check(URL(string: "https://books.example.com")!) == .unknown)
    }

    @Test func certificateProblemsAreExplained() {
        let report = AddressDiagnosis.report(address: "https://10.0.0.5", probe: probe(.tls("untrusted"), answered: false), rootProbe: nil, signIn: nil)
        #expect(report.lines.map(\.title) == ["Secure connection failed"])
    }

    @Test func aSingleSignOnRedirectPointsToTheBrowser() {
        let report = AddressDiagnosis.report(address: "https://books.example.test", probe: probe(.redirectedElsewhere(host: "sso.example.test")),
                                             rootProbe: nil, signIn: nil)
        #expect(report.lines.last?.title == "Sent to a sign-in page")
        #expect(report.lines.last?.detail?.contains("Sign in with the web page") == true, "the method is called Web Page since B3")
        #expect(report.suggestion?.method == .browser)
    }

    @Test func aWrongPathPrefixIsNamed() {
        let root = probe(nil, version: .tested)
        let report = AddressDiagnosis.report(address: "https://books.example.test/calibre", probe: probe(.notCWA("nothing at /calibre/health")),
                                             rootProbe: root, signIn: nil)
        #expect(report.lines.last?.title == "Wrong path")
        #expect(report.lines.last?.detail?.contains("Remove “/calibre”") == true)
        let noRoot = AddressDiagnosis.report(address: "https://books.example.test", probe: probe(.notCWA("HTTP 404")), rootProbe: nil, signIn: nil)
        #expect(noRoot.lines.last?.title == "Not Calibre-Web-Automated here")
    }

    @Test func aRateLimitedSignInSaysWhen() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let report = AddressDiagnosis.report(address: "http://127.0.0.1:18083", probe: probe(nil, version: .tested), rootProbe: nil,
                                             signIn: .rateLimited(until: now.addingTimeInterval(60)), now: now)
        #expect(report.lines.map(\.kind) == [.ok, .warning, .ok, .failure], "reachable, plain HTTP, version, sign-in")
        #expect(report.lines.last?.title == "Too many sign-ins")
        #expect(report.lines.last?.detail?.contains("3 sign-ins a minute") == true)
    }

    @Test func passwordLoginTurnedOffNamesTheOtherMethods() {
        let info = LoginPageInfo(hasPasswordForm: false, standardLoginDisabled: true, oauthProviders: [.generic, .github],
                                 genericLoginLabel: "Log in with Authentik")
        let report = AddressDiagnosis.report(address: "https://b.example.test", probe: probe(nil, version: .tested), rootProbe: nil,
                                             signIn: .passwordLoginOff(info))
        #expect(report.lines.last?.detail?.contains("Log in with Authentik") == true)
        #expect(report.lines.last?.detail?.contains("GitHub") == true)
    }

    @Test func aWorkingAddressIsAllGreen() {
        let report = AddressDiagnosis.report(address: "https://b.example.test", probe: probe(nil, version: .tested), rootProbe: nil,
                                             signIn: .signedIn(username: "editor", books: 36))
        #expect(report.isUsable)
        #expect(report.lines.map(\.title) == ["Reachable", "Secure connection (HTTPS)", "CWA \(ServerVersion.tested.description)", "Signed in as editor"])
    }
}
