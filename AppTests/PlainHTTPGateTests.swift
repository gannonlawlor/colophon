import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import Colophon

/// Records the host of every request (probes included) before the fake answers it.
final class RecordingTransport: HTTPTransport, @unchecked Sendable {
    let inner = FakeServerTransport()
    private let lock = NSLock()
    private var _hosts: [String] = []
    private var _down: Set<String> = []

    var hosts: [String] { lock.withLock { _hosts } }
    var down: Set<String> {
        get { lock.withLock { _down } }
        set { lock.withLock { _down = newValue } }
    }

    /// Answer `/health` with 404, like a server that is not CWA. (Its pages are not Calibre-Web's either.)
    var withoutHealth = false

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let host = request.url?.host() ?? ""
        lock.withLock { _hosts.append(host) }
        if down.contains(host) { throw URLError(.cannotConnectToHost) }
        if withoutHealth, request.url?.path == "/health", let url = request.url {
            return HTTPResponse(statusCode: 404, headers: ["Content-Type": "text/html"], body: Data("<h1>Not Found</h1>".utf8), url: url)
        }
        return try await inner.send(request)
    }

    func clearCookies() async { await inner.clearCookies() }
}

/// Item 1.6: iOS allows plain HTTP to any host (`NSAllowsArbitraryLoads`), so the per-address
/// "Use Plain HTTP" acceptance is the only gate. These prove a named plain-HTTP host is not
/// contacted at all, by any path, until the user accepts it.
@MainActor
@Suite("plain HTTP gate")
struct PlainHTTPGateTests {
    let transport = RecordingTransport()
    let defaults = UserDefaults(suiteName: "colophon.tests.\(UUID().uuidString)")!

    func makeApp() throws -> AppModel {
        AppModel(dependencies: AppDependencies(
            accountStore: InMemoryAccountStore(), libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)), transport: transport
        ))
    }

    @Test func atsAllowsArbitraryLoadsAndNothingThatWouldCancelIt() throws {
        let ats = try #require(Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any])
        #expect(ats["NSAllowsArbitraryLoads"] as? Bool == true)
        // Any of these makes iOS 10+ ignore NSAllowsArbitraryLoads (Apple's NSAllowsArbitraryLoads page).
        for key in ["NSAllowsLocalNetworking", "NSAllowsArbitraryLoadsInWebContent", "NSAllowsArbitraryLoadsForMedia"] {
            #expect(ats[key] == nil, "\(key) would switch plain HTTP to named hosts off again")
        }
        #expect(ats["NSExceptionDomains"] == nil)
    }

    @Test(arguments: ["http://books.lan:8083", "http://books.home.arpa", "http://books.example.com", "http://192.168.1.20:8083"])
    func testAddressSendsNothingBeforeTheAcceptance(url: String) async throws {
        let app = try makeApp()
        let address = ServerAddress(url: url, plainHTTPAcknowledged: false)
        let report = await AddressTester.run(address, credentials: Credentials(username: "editor", password: "secret"), app: app)
        #expect(transport.hosts.isEmpty, "\(transport.hosts)")
        #expect(report.lines.map(\.title) == ["Plain HTTP not accepted yet"])
        #expect(report.lines.first?.detail?.contains("nothing was sent") == true)
        #expect(report.lines.first?.detail?.contains("iOS") == false)
    }

    @Test func testAddressUsesAnAcceptedNamedHost() async throws {
        let app = try makeApp()
        let report = await AddressTester.run(ServerAddress(url: "http://books.lan", plainHTTPAcknowledged: true),
                                             credentials: Credentials(username: "editor", password: "secret"), app: app)
        #expect(transport.hosts.contains("books.lan"))
        #expect(report.isUsable, "\(report.lines)")
        #expect(report.lines.contains { $0.title == "Plain HTTP" })
    }

    @Test func connectSendsNothingBeforeTheAcceptance() async throws {
        let app = try makeApp()
        let model = ConnectionViewModel()
        model.serverURL = "http://books.home.arpa:8083"
        model.username = "editor"
        model.password = "secret"
        #expect(!model.canSubmit)
        await model.validate(using: app)
        guard case .failed(let message) = model.state else {
            Issue.record("expected a refusal, got \(model.state)")
            return
        }
        #expect(message == ConnectionViewModel.plainHTTPNotAcceptedMessage)
        #expect(transport.hosts.isEmpty, "\(transport.hosts)")
    }

    @Test func failoverNeverProbesAnUnacceptedNamedHost() async throws {
        let coordinator = ConnectionCoordinator(
            transport: transport, rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
            credentials: StaticCredentialProvider(Credentials(username: "editor", password: "secret")),
            sharedDefaults: defaults, probeTimeout: 1
        )
        coordinator.expectedVersion = { .tested }
        coordinator.knownBooks = { [1: "u1", 2: "u2", 3: "u3"] }
        let primary = ServerAddress(url: "https://primary.test")
        let named = ServerAddress(url: "http://books.lan:8083", plainHTTPAcknowledged: false)
        transport.down = ["primary.test"]
        _ = try coordinator.makeEndpoint(for: StoredAccount(addresses: [primary, named], username: "editor", password: "secret",
                                                            verifiedAddressIDs: [primary.id, named.id]))
        await coordinator.evaluate()
        #expect(!transport.hosts.contains("books.lan"), "not even /health")
        #expect(coordinator.statuses[named.id] == .unusable(.plainHTTPNotAllowed))
        #expect(AddressRow.note(for: coordinator.statuses[named.id]) == "Plain HTTP not accepted for this address")
    }

    @Test func aRememberedButUnacceptedAddressIsNotWhereALaunchStarts() throws {
        let coordinator = ConnectionCoordinator(
            transport: transport, rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
            credentials: StaticCredentialProvider(Credentials(username: "editor", password: "secret")),
            sharedDefaults: defaults, probeTimeout: 1
        )
        let primary = ServerAddress(url: "https://primary.test")
        let named = ServerAddress(url: "http://books.lan", plainHTTPAcknowledged: false)
        ActiveAddressRecord.save(named.id, defaults: defaults)
        let endpoint = try coordinator.makeEndpoint(for: StoredAccount(addresses: [primary, named], username: "editor", password: "secret",
                                                                       verifiedAddressIDs: [primary.id, named.id]))
        #expect(endpoint.configuration.baseURL.host() == "primary.test")
    }
}

@Suite("plain HTTP wording")
struct PlainHTTPExposureTests {
    @Test func exposureFollowsTheAddress() {
        #expect(PlainHTTPExposure(host: "books.tail1234.ts.net") == .tailscale)
        #expect(PlainHTTPExposure(host: "100.101.102.103") == .tailscale)
        for host in ["192.168.1.20", "10.0.0.5", "172.20.1.1", "169.254.3.4", "nas", "nas.local", "books.lan", "books.home.arpa",
                     "cwa.internal", "books.home", "books.localdomain", "[fd12::1]", "fe80::1", "BOOKS.LAN."] {
            #expect(PlainHTTPExposure(host: host) == .privateNetwork, "\(host)")
        }
        for host in ["books.example.com", "library.mydomain.net", "8.8.8.8", "books.lan.example.com", "[2001:db8::1]"] {
            #expect(PlainHTTPExposure(host: host) == .internet, "\(host)")
        }
        #expect(PlainHTTPExposure(url: "https://books.example.com") == nil, "not plain HTTP")
        #expect(PlainHTTPExposure(url: "http://127.0.0.1:8083") == nil, "this device")
        #expect(PlainHTTPExposure(url: "http://books.example.com") == .internet)
    }

    @Test func anInternetAddressGetsTheStrongerWarning() {
        let internet = PlainHTTPExposure.internet.acceptanceText
        #expect(internet.contains("cross the internet unencrypted"))
        #expect(internet.contains("Use https://"))
        #expect(!PlainHTTPExposure.privateNetwork.acceptanceText.contains("internet"))
        #expect(PlainHTTPExposure.privateNetwork.acceptanceText.contains("https://"), "https is still recommended")

        let report = AddressDiagnosis.report(address: "http://books.example.com",
                                             probe: AddressProbeResult(answered: true, version: .tested, problem: nil, latency: 0.01),
                                             rootProbe: nil, signIn: nil)
        #expect(report.lines.first { $0.title == "Plain HTTP" }?.detail?.contains("looks like an address on the internet") == true)
    }

    @Test func theWebSignInFollowsPlainHTTPOnlyToTheAcceptedServer() throws {
        func page(_ string: String) throws -> URL { try #require(URL(string: string)) }
        #expect(BrowserSignInModel.allowsPage(try page("http://books.lan:8083/login"), serverHost: "books.lan"))
        #expect(BrowserSignInModel.allowsPage(try page("https://auth.example.com/authorize"), serverHost: "books.lan"))
        #expect(BrowserSignInModel.allowsPage(try page("http://127.0.0.1:18090/login"), serverHost: "books.lan"), "this device")
        #expect(!BrowserSignInModel.allowsPage(try page("http://auth.example.com/authorize"), serverHost: "books.lan"))
        #expect(!BrowserSignInModel.allowsPage(try page("http://sso.lan/authorize"), serverHost: "books.lan"))
        #expect(!BrowserSignInModel.allowsPage(try page("http://books.lan/"), serverHost: "books.example.com"))
    }

    @Test func noDiagnosisSaysIOSRefusesTheName() {
        let report = AddressDiagnosis.report(address: "http://books.lan",
                                             probe: AddressProbeResult(answered: false, version: nil, problem: .plainHTTPNotAllowed, latency: 0),
                                             rootProbe: nil, signIn: nil)
        #expect(report.lines.map(\.title) == ["Plain HTTP not accepted yet"])
        for line in report.lines { #expect(line.detail?.contains("iOS") == false) }
    }
}

/// Item 1.2: the support range in the same plain words everywhere.
@MainActor
@Suite("support range wording")
struct ServerSupportTests {
    func connect(_ transport: RecordingTransport) async throws -> ConnectionViewModel.State {
        let app = AppModel(dependencies: AppDependencies(
            accountStore: InMemoryAccountStore(), libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)), transport: transport
        ))
        let model = ConnectionViewModel()
        model.serverURL = "https://books.example.com"
        model.username = "editor"
        model.password = "secret"
        await model.validate(using: app)
        return model.state
    }

    @Test func connectingToAServerWithoutCWAsStatusPageSaysWhatItIs() async throws {
        let transport = RecordingTransport()
        transport.withoutHealth = true
        guard case .failed(let message) = try await connect(transport) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(message == ServerSupport.notCWA)
    }

    @Test func connectingToAnotherMajorVersionNamesTheSupportedOne() async throws {
        let transport = RecordingTransport()
        transport.inner.version = "CWA/v6.0.0"
        guard case .failed(let message) = try await connect(transport) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(message.contains("Calibre-Web-Automated 6.0.0") && message.contains("CWA 4.x and 5.x only"))
    }

    @Test func theSummaryStatesThePolicy() {
        let summary = ServerSupport.summary
        #expect(summary.contains("Calibre-Web-Automated (CWA) 4.x or 5.x, Calibre-Web-NextGen 4.x or Calibre-Web 0.6.28 and later"))
        #expect(summary.contains("tested with \(ServerSupport.testedVersions);"), "every tested version is named")
        #expect(summary.contains("read-only until you turn editing on in Settings → Server & Editing"))
    }

    @Test func versionLinesFollowTheCompatibility() throws {
        let untested = try #require(ServerVersion("CWA/v4.1.0"))
        let other = try #require(ServerVersion("CWA/v6.0.0"))
        #expect(ServerSupport.versionLine(.tested).kind == .ok)
        let warning = ServerSupport.versionLine(untested)
        #expect(warning.kind == .warning)
        #expect(warning.detail?.contains("read-only") == true && warning.detail?.contains("Settings → Server & Editing") == true)
        #expect(ServerSupport.versionLine(try #require(ServerVersion("Calibre-Web-NextGen/v4.9.0"))).title == "NextGen 4.9.0")
        let hidden = ServerSupport.versionLine(.calibreWebWithoutNumber)
        #expect(hidden.kind == .warning && hidden.title == "Calibre-Web")
        #expect(hidden.detail?.contains("administrators only") == true)
        let failure = ServerSupport.versionLine(other)
        #expect(failure.kind == .failure)
        #expect(failure.detail?.contains("CWA 4.x and 5.x only") == true)
    }

    @Test func aServerWithoutHealthIsNamedInPlainWords() {
        #expect(ServerSupport.connectionMessage(for: CWAError.unsupportedServer("no /health route (not Calibre-Web-Automated?)")) == ServerSupport.notCWA)
        #expect(ServerSupport.connectionMessage(for: CWAError.unsupportedServer("unrecognised version x")) == ServerSupport.unreadableVersion)
        #expect(ServerSupport.connectionMessage(for: CWAError.unsupportedServer("/health requires authentication (a gateway in front of CWA?)")) == nil)
        #expect(ServerSupport.notCWA.contains("doesn’t look like one Colophon supports"))
        #expect(!ServerSupport.notCWA.contains("/health"))

        let report = AddressDiagnosis.report(address: "https://books.example.com",
                                             probe: AddressProbeResult(answered: true, version: nil, problem: .notCWA("nothing at /health (wrong path?)"), latency: 0.01),
                                             rootProbe: nil, signIn: nil)
        let line = report.lines.first { $0.title == "No supported server here" }
        #expect(line?.detail?.contains("Calibre-Web 0.6.28 and later") == true)
        #expect(line?.detail?.contains("/health") == false)
    }
}
