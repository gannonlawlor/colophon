import Foundation
import Testing
@testable import CWAClient

@Suite("addresses: failover state machine")
struct AddressFailoverTests {
    let tailnet = UUID()
    let lan = UUID()
    let publicProxy = UUID()

    func ok(_ latency: TimeInterval = 0.1) -> AddressProbeResult {
        AddressProbeResult(answered: true, version: .tested, problem: nil, latency: latency)
    }

    func down(_ problem: AddressProbeResult.Problem = .noAnswer("timed out")) -> AddressProbeResult {
        AddressProbeResult(answered: false, version: nil, problem: problem, latency: 4)
    }

    @Test func theFirstAddressThatAnswersIsUsed() {
        var machine = AddressFailover(order: [tailnet, lan], active: tailnet, verified: [tailnet, lan])
        #expect(machine.handle(.evaluate) == [.probeAll])
        #expect(machine.handle(.probed([tailnet: down(.nameNotFound), lan: ok()])) == [.activate(lan)])
        #expect(machine.active == lan)
        #expect(!machine.isUsingPrimary)
        #expect(machine.status(of: tailnet) == .unusable(.nameNotFound))
    }

    @Test func aPathChangeSwitchesBackToTheFirstAddress() {
        var machine = AddressFailover(order: [tailnet, lan], active: lan, verified: [tailnet, lan])
        #expect(machine.handle(.pathChanged) == [.probeAll])
        #expect(machine.handle(.probed([tailnet: ok(), lan: ok()])) == [.activate(tailnet)])
        #expect(machine.isUsingPrimary)
    }

    @Test func aStillUsableActiveAddressIsKeptWithoutEffects() {
        var machine = AddressFailover(order: [tailnet, lan], active: tailnet, verified: [tailnet])
        _ = machine.handle(.evaluate)
        #expect(machine.handle(.probed([tailnet: ok(), lan: down()])) == [])
        #expect(!machine.isEvaluating)
    }

    @Test func anUnverifiedAddressIsCheckedBeforeUse() {
        var machine = AddressFailover(order: [tailnet, lan], active: tailnet, verified: [tailnet])
        _ = machine.handle(.evaluate)
        #expect(machine.handle(.probed([tailnet: down(), lan: ok()])) == [.verify(lan)])
        #expect(machine.active == tailnet, "not used before the check")
        #expect(machine.handle(.verified(lan, .same)) == [.activate(lan)])
        #expect(machine.verified.contains(lan))
    }

    @Test func anotherLibraryIsNeverUsed() {
        var machine = AddressFailover(order: [tailnet, publicProxy, lan], active: tailnet, verified: [tailnet, lan])
        _ = machine.handle(.evaluate)
        #expect(machine.handle(.probed([tailnet: down(), publicProxy: ok(), lan: ok()])) == [.verify(publicProxy)])
        #expect(machine.handle(.verified(publicProxy, .differentLibrary("Book 3 differs"))) == [.activate(lan)])
        #expect(machine.status(of: publicProxy) == .differentLibrary("Book 3 differs"))
        // Later rounds skip it without checking again.
        _ = machine.handle(.pathChanged)
        #expect(machine.handle(.probed([tailnet: down(), publicProxy: ok(), lan: ok()])) == [])
    }

    @Test func aCheckThatCouldNotRunFallsThroughToTheNextAddress() {
        var machine = AddressFailover(order: [tailnet, lan, publicProxy], active: tailnet, verified: [tailnet, publicProxy])
        _ = machine.handle(.evaluate)
        #expect(machine.handle(.probed([tailnet: down(), lan: ok(), publicProxy: ok()])) == [.verify(lan)])
        #expect(machine.handle(.verificationFailed(lan, "rate limited")) == [.activate(publicProxy)])
        #expect(machine.status(of: lan) == .unchecked("rate limited"))
    }

    @Test func nothingUsableKeepsTheActiveAddress() {
        var machine = AddressFailover(order: [tailnet, lan], active: lan, verified: [tailnet, lan])
        _ = machine.handle(.requestFailed(address: lan))
        #expect(machine.handle(.probed([tailnet: down(.offline), lan: down(.offline)])) == [.noneUsable])
        #expect(machine.active == lan)
    }

    @Test func onlyFailuresOfTheActiveAddressTriggerARound() {
        var machine = AddressFailover(order: [tailnet, lan], active: tailnet, verified: [tailnet, lan])
        #expect(machine.handle(.requestFailed(address: lan)) == [])
        #expect(machine.handle(.requestFailed(address: tailnet)) == [.probeAll])
    }

    @Test func triggersDuringARoundAreFoldedIntoOneMore() {
        var machine = AddressFailover(order: [tailnet, lan], active: tailnet, verified: [tailnet, lan])
        #expect(machine.handle(.evaluate) == [.probeAll])
        #expect(machine.handle(.pathChanged) == [])
        #expect(machine.handle(.requestFailed(address: tailnet)) == [])
        #expect(machine.handle(.probed([tailnet: ok(), lan: ok()])) == [.probeAll], "one more round, not two")
        #expect(machine.handle(.probed([tailnet: ok(), lan: ok()])) == [])
    }

    @Test func editingTheListReevaluatesAndForgetsRemovedAddresses() {
        var machine = AddressFailover(order: [tailnet, lan], active: lan, verified: [tailnet, lan])
        #expect(machine.handle(.addressesChanged([tailnet])) == [.probeAll])
        #expect(machine.active == nil)
        #expect(machine.verified == [tailnet])
        #expect(machine.handle(.probed([tailnet: ok()])) == [.activate(tailnet)])
    }
}

@Suite("addresses: same server")
struct SameServerTests {
    let version = ServerVersion.tested
    let known = [1: "aaa", 2: "bbb", 3: "ccc"]

    @Test func matchingBooksAndVersionAreTheSameServer() {
        let verdict = SameServerCheck.decide(expectedVersion: version, candidateVersion: ServerVersion("v4.0.8")!,
                                             known: known, listed: [(3, "CCC"), (9, "zzz")])
        #expect(verdict == .same)
    }

    @Test func aBookWithAnotherUUIDIsAnotherLibrary() {
        let verdict = SameServerCheck.decide(expectedVersion: version, candidateVersion: version,
                                             known: known, listed: [(2, "bbb"), (3, "xxx")])
        guard case .differentLibrary = verdict else { Issue.record("\(verdict)"); return }
        #expect(!verdict.isUsable)
    }

    @Test func anUpgradedServerIsStillTheSameLibrary() {
        let newer = ServerVersion("v4.0.9")!
        #expect(SameServerCheck.decide(expectedVersion: version, candidateVersion: newer, known: known, listed: [(1, "aaa")])
                == .sameLibraryNewVersion(newer))
    }

    @Test func withNoSharedBookTheKnownUUIDsDecide() {
        #expect(SameServerCheck.decide(expectedVersion: version, candidateVersion: version, known: known,
                                       listed: [(50, "new")], knownUUIDsFound: true) == .same)
        guard case .differentLibrary = SameServerCheck.decide(expectedVersion: version, candidateVersion: version, known: known,
                                                              listed: [(50, "new")], knownUUIDsFound: false)
        else { Issue.record("expected another library"); return }
        guard case .undecided = SameServerCheck.decide(expectedVersion: version, candidateVersion: version, known: known,
                                                       listed: [(50, "new")], knownUUIDsFound: nil)
        else { Issue.record("expected undecided"); return }
    }

    @Test func beforeTheFirstSyncOnlyTheVersionCounts() {
        #expect(SameServerCheck.decide(expectedVersion: version, candidateVersion: version, known: [:], listed: [(1, "x")]) == .same)
        guard case .undecided = SameServerCheck.decide(expectedVersion: version, candidateVersion: ServerVersion("v3.1.0")!,
                                                       known: [:], listed: [])
        else { Issue.record("expected undecided"); return }
    }
}

@Suite("addresses: probe and switching")
struct AddressProbeTests {
    let config: ServerConfiguration

    init() throws {
        config = try ServerConfiguration(serverURL: "https://books.example.test/calibre")
    }

    @Test func healthJSONIsUsable() {
        let response = HTTPResponse.json(Data(#"{"status":"ok","version":"CWA/v4.0.8"}"#.utf8))
        let result = AddressProbe.classify(response, configuration: config, latency: 0.2)
        #expect(result.isUsable)
        #expect(result.version == .tested)
    }

    /// CWA 3.1.4 answers every /health with 503 "degraded" (a path bug); the version is still there.
    @Test func aDegradedHealthAnswerStillNamesTheVersion() throws {
        let degraded = HTTPResponse.json(Data(#"{"status":"degraded","uptime":2.3,"version":"CWA/V3.1.4"}"#.utf8), status: 503)
        let result = AddressProbe.classify(degraded, configuration: config, latency: 0.1)
        #expect(result.answered && result.problem == nil)
        #expect(result.version == ServerVersion("CWA/v3.1.4"))
        let proxyError = AddressProbe.classify(.html("<title>503 Service Unavailable</title>", status: 503), configuration: config, latency: 0)
        guard case .notCWA = proxyError.problem else { Issue.record("\(proxyError)"); return }
    }

    @Test func gatewaysAndWrongPathsAreNamed() {
        let sso = AddressProbe.classify(.redirect(to: "https://sso.example.test/authorize?x=1"), configuration: config, latency: 0)
        #expect(sso.problem == .redirectedElsewhere(host: "sso.example.test"))
        let gate = AddressProbe.classify(.html("<title>Unauthorized</title>", status: 401), configuration: config, latency: 0)
        #expect(gate.problem == .gatewayRefused(status: 401))
        let wrongPath = AddressProbe.classify(.html("<title>404</title>", status: 404), configuration: config, latency: 0)
        guard case .notCWA(let reason) = wrongPath.problem else { Issue.record("\(wrongPath)"); return }
        #expect(reason.contains("/calibre/health"))
        #expect(wrongPath.answered && !wrongPath.isUsable)
    }

    @Test func networkErrorsAreSorted() {
        #expect(AddressProbe.problem(for: URLError(.cannotFindHost)) == .nameNotFound)
        #expect(AddressProbe.problem(for: URLError(.notConnectedToInternet)) == .offline)
        guard case .tls = AddressProbe.problem(for: URLError(.serverCertificateUntrusted)) else { Issue.record("tls"); return }
        guard case .noAnswer = AddressProbe.problem(for: URLError(.timedOut)) else { Issue.record("timeout"); return }
    }

    @Test func aProbeSendsNoCookiesOrCredentials() async {
        let transport = StubTransport { request in
            #expect(request.httpShouldHandleCookies == false)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.url?.path == "/calibre/health")
            return .json(Data(#"{"version":"CWA/v4.0.8"}"#.utf8), url: request.url!)
        }
        let result = await AddressProbe.run(config, transport: transport)
        #expect(result.isUsable)
    }

    @Test func switchingTheEndpointSignsInOnceAtTheNewAddressWithItsHeaders() async throws {
        let server = FakeCWAServer()
        let first = try ServerConfiguration(serverURL: "http://cwa.test")
        let second = try ServerConfiguration(serverURL: "http://cwa-lan.test", customHeaders: [CustomHeader(name: "X-Gate", value: "1")])
        let endpoint = ServerEndpoint(first, addressID: UUID())
        let client = CWAClient(session: CWASession(
            endpoint: endpoint, transport: server.transport,
            credentialProvider: StaticCredentialProvider(Credentials(username: "editor", password: "secret")),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10))
        ))
        try await client.login(Credentials(username: "editor", password: "secret"))
        _ = try await client.session.currentCSRFToken()
        let newID = UUID()
        #expect(endpoint.activate(second, addressID: newID))
        #expect(!endpoint.activate(second, addressID: newID), "already active")
        server.expireSession() // the fake keeps one session; another host has none
        _ = try await client.listBooks(offset: 0)
        #expect(server.loginPostCount == 2)
        let last = try #require(server.transport.requests.last)
        #expect(last.url?.host() == "cwa-lan.test")
        #expect(last.value(forHTTPHeaderField: "X-Gate") == "1")
        #expect(client.configuration.baseURL.host() == "cwa-lan.test")
        // The CSRF token of the old host is not reused.
        try await client.toggleRead(bookID: 1)
        let toggle = try #require(server.transport.requests.last { $0.url?.path == "/ajax/toggleread/1" })
        #expect(toggle.url?.host() == "cwa-lan.test")
        #expect(server.transport.requests.filter { $0.url?.path == "/me" }.count == 2)
    }

    @Test func cookiesAreClearedPerHost() {
        let cookie = HTTPCookie(properties: [.domain: ".example.test", .path: "/", .name: "a", .value: "1"])!
        #expect(URLSessionTransport.cookie(cookie, appliesTo: "books.example.test"))
        #expect(URLSessionTransport.cookie(cookie, appliesTo: "example.test"))
        #expect(!URLSessionTransport.cookie(cookie, appliesTo: "other.test"))
        let exact = HTTPCookie(properties: [.domain: "127.0.0.1", .path: "/", .name: "a", .value: "1"])!
        #expect(URLSessionTransport.cookie(exact, appliesTo: "127.0.0.1"))
        #expect(!URLSessionTransport.cookie(exact, appliesTo: "localhost"))
    }
}
