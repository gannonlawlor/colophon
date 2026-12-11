import Foundation
import Testing
@testable import CWAClient

/// Release plan 1.9: what real gateways answer (observed live against Authelia 4.39 behind Caddy,
/// authentik, oauth2-proxy; docs/COMPATIBILITY.md "Gateways"), and what the client makes of it.
@Suite("gateways in front of CWA")
struct GatewayTests {
    static let books = URL(string: "https://books.example.test/health")!

    func configuration(_ url: String = "https://books.example.test", headers: [CustomHeader] = []) throws -> ServerConfiguration {
        try ServerConfiguration(serverURL: url, customHeaders: headers)
    }

    /// Authelia answers a request whose `Accept` does not name HTML with 401 and its portal's address.
    func autheliaUnauthorized(_ path: String = "/health") -> HTTPResponse {
        HTTPResponse(statusCode: 401, headers: [
            "Location": "https://auth.example.test/?rd=https%3A%2F%2Fbooks.example.test\(path)&rm=GET",
            "Content-Type": "text/html; charset=utf-8",
        ], body: Data("<a href=\"https://auth.example.test/\">401 Unauthorized</a>".utf8), url: Self.books)
    }

    // MARK: Detection

    @Test func autheliasUnauthorizedWithALocationIsASignIn() throws {
        let gateway = try #require(GatewayDetection.signIn(autheliaUnauthorized(), configuration: try configuration()))
        #expect(gateway.host == "auth.example.test")
        #expect(gateway.product == "Authelia")
    }

    @Test func authentiksSameHostOutpostRedirectIsASignIn() throws {
        let response = HTTPResponse(statusCode: 302, headers: ["Location": "/outpost.goauthentik.io/start?rd=https%3A%2F%2Fbooks.example.test%2Fhealth"], url: Self.books)
        let gateway = try #require(GatewayDetection.signIn(response, configuration: try configuration()))
        #expect(gateway.host == "books.example.test")
        #expect(gateway.product == "authentik")
    }

    @Test func oauth2ProxysSignInPageIsASignIn() throws {
        let page = #"<html><body><form method="GET" action="/oauth2/start"><button type="submit">Sign in with OpenID Connect</button></form></body></html>"#
        let response = HTTPResponse(statusCode: 403, headers: ["Content-Type": "text/html"], body: Data(page.utf8), url: Self.books)
        #expect(GatewayDetection.signIn(response, configuration: try configuration())?.product == "oauth2-proxy")
    }

    @Test func cloudflareAccessIsNamed() throws {
        let response = HTTPResponse(statusCode: 302, headers: ["Location": "https://team.cloudflareaccess.com/cdn-cgi/access/login/books.example.test?redirect_url=%2F"], url: Self.books)
        #expect(GatewayDetection.signIn(response, configuration: try configuration())?.product == "Cloudflare Access")
    }

    @Test func cwasOwnAnswersAreNotGateways() throws {
        let config = try configuration()
        for response in [
            HTTPResponse(statusCode: 302, headers: ["Location": "/login?next=%2Fme"], url: Self.books),
            HTTPResponse(statusCode: 308, headers: ["Location": "https://books.example.test/opds/"], url: Self.books),
            HTTPResponse(statusCode: 403, headers: ["Content-Type": "text/html"], body: Data("<title>403 Forbidden</title>".utf8), url: Self.books),
            HTTPResponse(statusCode: 401, headers: ["WWW-Authenticate": "Basic realm=\"Authentication Required\""], url: Self.books),
            HTTPResponse(statusCode: 200, url: Self.books),
        ] {
            #expect(GatewayDetection.signIn(response, configuration: config) == nil, "\(response.statusCode)")
        }
    }

    // MARK: Address probe

    @Test func theProbeReadsAutheliasUnauthorizedAsASignInRedirect() throws {
        let result = AddressProbe.classify(autheliaUnauthorized(), configuration: try configuration(), latency: 0.1)
        #expect(result.problem == .redirectedElsewhere(host: "auth.example.test", product: "Authelia"))
        #expect(result.reachedGateway)
        #expect(!result.isUsable)
    }

    @Test func theProbeReadsAProxysBasicChallenge() throws {
        let response = HTTPResponse(statusCode: 401, headers: ["WWW-Authenticate": "Basic realm=\"Books\""], url: Self.books)
        let result = AddressProbe.classify(response, configuration: try configuration(), latency: 0.1)
        #expect(result.problem == .proxyPassword(realm: "Books"))
    }

    @Test func aSameHostRedirectThatIsNoGatewayIsStillNotCWA() throws {
        let response = HTTPResponse(statusCode: 302, headers: ["Location": "/somewhere"], url: Self.books)
        guard case .notCWA? = AddressProbe.classify(response, configuration: try configuration(), latency: 0).problem else {
            Issue.record("expected notCWA")
            return
        }
    }

    // MARK: Session requests

    @Test func aGatewaysUnauthorizedEndsTheSession() throws {
        let config = try configuration()
        let json = HTTPRequest(path: "/ajax/listbooks", expects: .json)
        #expect(ResponseClassifier.classify(autheliaUnauthorized("/ajax/listbooks"), for: json, configuration: config) == .loggedOut)
        let outpost = HTTPResponse(statusCode: 302, headers: ["Location": "/outpost.goauthentik.io/start?rd=x"], url: Self.books)
        let html = HTTPRequest(path: "/me", expects: .html)
        #expect(ResponseClassifier.classify(outpost, for: html, configuration: config) == .loggedOut,
                "an HTML read sent to authentik's outpost is not a success")
    }

    // MARK: Kobo

    func koboClient(_ handler: @escaping StubTransport.Handler) throws -> CWAClient {
        CWAClient(session: CWASession(configuration: try configuration(), transport: StubTransport(handler), credentialProvider: nil))
    }

    @Test func koboRequestsStoppedByAGatewaySayWhy() async throws {
        let client = try koboClient { request in
            HTTPResponse(statusCode: 401, headers: ["Location": "https://auth.example.test/?rd=x&rm=GET"], url: request.url!)
        }
        await #expect(throws: KoboSyncError.blockedByGateway("Authelia (auth.example.test)")) {
            _ = try await client.koboReadingState(token: KoboTests.token, bookUUID: KoboTests.uuid)
        }
        let put = try koboClient { request in
            HTTPResponse(statusCode: 303, headers: ["Location": "https://auth.example.test/?rd=x&rm=PUT"], url: request.url!)
        }
        await #expect(throws: KoboSyncError.blockedByGateway("Authelia (auth.example.test)"),
                      "before the fix a write was taken for an unknown book and silently dropped") {
            try await put.updateKoboReadingState(token: KoboTests.token, update: KoboStateUpdate(
                bookUUID: KoboTests.uuid, progressPercent: 1, contentSourceProgressPercent: 1, location: nil, status: .reading))
        }
    }

    @Test func theKoboStoreHandOffIsStillAnUnknownBook() async throws {
        let client = try koboClient { request in .redirect(to: "https://storeapi.kobo.com/v1/library/x/state", url: request.url!) }
        #expect(try await client.koboReadingState(token: KoboTests.token, bookUUID: KoboTests.uuid) == nil)
    }

    // MARK: Failover

    @Test func aCheckedAddressBehindAGatewayIsUsed() {
        let outside = UUID(), home = UUID()
        let gateway = AddressProbeResult(answered: true, version: nil, problem: .redirectedElsewhere(host: "auth.example.test"), latency: 0.2)
        let down = AddressProbeResult(answered: false, version: nil, problem: .noAnswer("timed out"), latency: 4)
        var machine = AddressFailover(order: [home, outside], active: home, verified: [home, outside])
        _ = machine.handle(.evaluate)
        #expect(machine.handle(.probed([home: down, outside: gateway])) == [.activate(outside)],
                "away from home, the gateway address is the way in (before the fix: no address usable)")
        #expect(machine.status(of: outside) == .usable(latency: 0.2))
    }

    /// oauth2-proxy (seen with v7.12): a request that does not accept HTML gets 401 "{}" without a
    /// Location; a browser gets a redirect to the identity provider. The probe asks again as a
    /// browser and reports the sign-in, so Web Page is suggested instead of Headers Only.
    @Test func theProbeAsksAgainAsABrowserWhenAGatewayAnswersWithABare401() async throws {
        let transport = StubTransport { request in
            if request.value(forHTTPHeaderField: "Accept")?.contains("text/html") == true {
                return HTTPResponse(statusCode: 302, headers: [
                    "Location": "https://dex.example.test/dex/auth?client_id=oauth2-proxy&redirect_uri=https%3A%2F%2Fbooks.example.test%2Foauth2%2Fcallback",
                ], url: request.url!)
            }
            return HTTPResponse(statusCode: 401, headers: ["Content-Type": "application/json"], body: Data("{}".utf8), url: request.url!)
        }
        let result = await AddressProbe.run(try configuration(), transport: transport)
        #expect(result.problem == .redirectedElsewhere(host: "dex.example.test", product: "oauth2-proxy"),
                "named from the provider's return address")
        #expect(transport.requests.count == 2)

        // A service-token gateway refuses both: still a refusal (Headers Only).
        let refusing = StubTransport { request in HTTPResponse(statusCode: 403, url: request.url!) }
        #expect(await AddressProbe.run(try configuration(), transport: refusing).problem == .gatewayRefused(status: 403))
    }

    /// CWA 4.0.8 with OAuth login on forces Secure session cookies: at a plain-HTTP address the
    /// app says so before posting the password (the post would only fail with a CSRF 400).
    @Test func aSecureSessionCookieOverPlainHTTPIsExplained() async throws {
        let loginPage = #"<form method="POST"><input type="hidden" name="csrf_token" value="t"><input name="username"><input type="password" name="password"></form>"#
        let transport = StubTransport { request in
            HTTPResponse(statusCode: 200, headers: [
                "Content-Type": "text/html; charset=utf-8",
                "Set-Cookie": "session=abc.def; Secure; HttpOnly; Path=/; SameSite=Lax",
            ], body: Data(loginPage.utf8), url: request.url!)
        }
        let session = CWASession(configuration: try configuration("http://192.168.1.20:8083"), transport: transport,
                                 credentialProvider: StaticCredentials(Credentials(username: "editor", password: "pw")))
        await #expect(throws: CWAError.rejected(CWASession.secureCookieOverHTTPMessage)) {
            try await session.login(Credentials(username: "editor", password: "pw"))
        }
        #expect(!transport.requests.contains { $0.httpMethod == "POST" }, "the password is not sent")

        #expect(!CWASession.setsSecureSessionCookie(HTTPResponse(statusCode: 200, headers: ["Set-Cookie": "session=a; HttpOnly; Path=/"],
                                                                 url: URL(string: "http://x")!)))
        #expect(CWASession.setsSecureSessionCookie(HTTPResponse(statusCode: 200, headers: ["Set-Cookie": "remember_token=x; Path=/, session=a; Secure; Path=/"],
                                                                url: URL(string: "http://x")!)))
    }

    @Test func anUncheckedAddressBehindAGatewayIsNotUsed() {
        let first = UUID(), other = UUID()
        let gateway = AddressProbeResult(answered: true, version: nil, problem: .redirectedElsewhere(host: "auth.example.test"), latency: 0.2)
        let down = AddressProbeResult(answered: false, version: nil, problem: .noAnswer("timed out"), latency: 4)
        var machine = AddressFailover(order: [first, other], active: first, verified: [first])
        _ = machine.handle(.evaluate)
        #expect(machine.handle(.probed([first: down, other: gateway])) == [.noneUsable, .signInNeeded(other)],
                "not used unchecked: a sign-in there is asked for instead")
        #expect(machine.status(of: other) != .usable(latency: 0.2))
    }

    /// A web-page sign-in's session belongs to one host: the gateway address is down, the direct
    /// address answers but refuses the check (no session there). The machine asks for a sign-in
    /// there, never uses it unchecked, and uses it once the check passes after the sign-in.
    @Test func anAddressWithoutASessionAsksForASignInThenIsChecked() {
        let gatewayAddress = UUID(), direct = UUID()
        let down = AddressProbeResult(answered: false, version: nil, problem: .noAnswer("refused"), latency: 0.1)
        let cwa = AddressProbeResult(answered: true, version: .tested, problem: nil, latency: 0.05)
        var machine = AddressFailover(order: [gatewayAddress, direct], active: gatewayAddress, verified: [gatewayAddress])
        _ = machine.handle(.evaluate)
        #expect(machine.handle(.probed([gatewayAddress: down, direct: cwa])) == [.verify(direct)])
        #expect(machine.handle(.needsSignIn(direct)) == [.noneUsable, .signInNeeded(direct)])
        #expect(machine.status(of: direct) == .needsSignIn)
        #expect(machine.active == gatewayAddress, "nothing switches before the check")

        // After the sign-in, the next round checks it again and uses it.
        _ = machine.handle(.evaluate)
        #expect(machine.handle(.probed([gatewayAddress: down, direct: cwa])) == [.verify(direct)])
        #expect(machine.handle(.verified(direct, .same)) == [.activate(direct)])
    }

    /// A signed-out address is only offered for sign-in while no checked address answers.
    @Test func noSignInIsAskedForWhileACheckedAddressAnswers() {
        let first = UUID(), other = UUID()
        let cwa = AddressProbeResult(answered: true, version: .tested, problem: nil, latency: 0.05)
        let gateway = AddressProbeResult(answered: true, version: nil, problem: .redirectedElsewhere(host: "auth.example.test"), latency: 0.2)
        var machine = AddressFailover(order: [other, first], active: first, verified: [first])
        _ = machine.handle(.evaluate)
        #expect(machine.handle(.probed([first: cwa, other: gateway])) == [])
    }

    // MARK: HTTP Basic at a proxy

    @Test func anAddressWithItsOwnAuthorizationKeepsItOnEveryRoute() async throws {
        let header = CustomHeader(name: "Authorization", value: "Basic cHJveHk6c2VjcmV0")
        let transport = StubTransport { request in .html("<feed/>", url: request.url!) }
        let session = CWASession(configuration: try configuration(headers: [header]), transport: transport,
                                 credentialProvider: StaticCredentials(Credentials(username: "editor", password: "pw")))
        #expect(!session.basicRoutesUsable)
        #expect(!CWAClient(session: session).supportsFeeds)
        await #expect(throws: CWAError.unauthorized(.noCredentials)) {
            _ = try await session.send(HTTPRequest(path: "/opds", auth: .basic, expects: .xml))
        }
        #expect(transport.requests.isEmpty, "CWA's credentials never replace the proxy's")
        let plain = CWASession(configuration: try configuration(), transport: transport, credentialProvider: nil)
        #expect(plain.basicRoutesUsable)
    }

    /// A gateway's sign-in host belongs to the address: remembered once, as an origin, never the
    /// address's own host; kept by the pin cleanup; and read from profiles stored before it existed.
    @Test func signInHostsBelongToTheirAddress() throws {
        var address = ServerAddress(url: "https://books.gw.test:8443")
        address.rememberSignInHosts([URL(string: "https://auth.gw.test:8443/?rd=x")!,
                                     URL(string: "https://books.gw.test:8443")!,
                                     URL(string: "https://AUTH.gw.test:8443")!])
        #expect(address.signInHosts == ["https://auth.gw.test:8443"])
        #expect(address.certificateURLs.compactMap(CertificateTrustStore.key(for:)) == ["books.gw.test:8443", "auth.gw.test:8443"])

        let store = CertificateTrustStore()
        for host in ["books.gw.test", "auth.gw.test", "gone.test"] {
            store.trust(CertificateInfo(host: host, port: 8443, sha256: "AA", subject: host))
        }
        store.forgetAll(except: address.certificateURLs)
        #expect(store.allPins.map(\.certificate.key).sorted() == ["auth.gw.test:8443", "books.gw.test:8443"])

        let old = #"{"id":"\#(UUID().uuidString)","url":"https://books.gw.test"}"#
        #expect(try JSONDecoder().decode(ServerAddress.self, from: Data(old.utf8)).signInHosts.isEmpty)
        let round = try JSONDecoder().decode(ServerAddress.self, from: JSONEncoder().encode(address))
        #expect(round.signInHosts == address.signInHosts)
    }
}

private struct StaticCredentials: CredentialProvider {
    let value: Credentials
    init(_ value: Credentials) { self.value = value }
    func credentials() async -> Credentials? { value }

}
