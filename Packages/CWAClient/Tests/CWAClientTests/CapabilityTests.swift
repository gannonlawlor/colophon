import Foundation
import Testing
@testable import CWAClient

@Suite("server capabilities")
struct CapabilityTests {
    let server = FakeCWAServer()

    func makeClient(basic: CWASession.BasicAuthPolicy = .credentials) throws -> CWAClient {
        CWAClient(session: CWASession(
            configuration: try ServerConfiguration(serverURL: "http://cwa.test", customHeaders: []),
            transport: server.transport,
            credentialProvider: StaticCredentialProvider(Credentials(username: "editor", password: "secret")),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
            basicPolicy: basic
        ))
    }

    static let admin = AccountPermissions(isAdmin: true, canUpload: true, canEdit: true, canDelete: nil, canDownload: nil)
    static let editor = AccountPermissions(isAdmin: false, canUpload: false, canEdit: true, canDelete: nil, canDownload: nil)
    static let version = ServerVersion("CWA/v4.0.8")!

    @Test func everythingPresentOn408() async throws {
        let client = try makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        let logins = server.loginPostCount
        let before = server.requestLog.count
        let found = try await client.probeCapabilities(version: Self.version, permissions: Self.admin, sampleBookUUID: "uuid-2")
        #expect(found.isComplete)
        #expect(found.serverVersion == "CWA/v4.0.8")
        #expect(found.singleFieldEdits == true && found.toggleRoutes == true)
        #expect(found.opdsFeeds == true && found.magicShelves == true && found.bookDetailsRoute == true)
        #expect(found.koboSync == true && found.cwaAdminRoutes == true && found.metadataProviders == true)
        #expect(found.uploads == true)
        #expect(server.loginPostCount == logins, "probes reuse the session and never log in")
        let probes = server.requestLog.dropFirst(before)
        let methods = Set(probes.map { $0.split(separator: " ")[0] })
        #expect(methods == ["GET", "OPTIONS"], "probes only read: \(server.requestLog)")
        #expect(probes.filter { $0.hasPrefix("OPTIONS") } == ["OPTIONS /ajax/editbooks/title", "OPTIONS /ajax/toggleread/0"],
                "a GET cannot tell a POST-only route from a missing one on CWA (the catch-all route answers both)")
    }

    @Test func aGetOfAPostOnlyRouteAnswersTheLibraryPage() async throws {
        // Why the write routes are probed with OPTIONS: on CWA 4.0.8 a GET of a POST-only route
        // and a GET of a route that does not exist both answer 200 with the library page.
        let client = try makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        let page = try await client.session.send(HTTPRequest(path: "/ajax/editbooks/title", expects: .html))
        #expect(page.statusCode == 200 && page.bodyText.contains("Books (2)"))
    }

    @Test func optionsAndReadAnswersAreReadAsCWASendsThem() throws {
        let url = URL(string: "http://cwa.test/x")!
        func options(_ allow: String?, status: Int = 200) -> CWAClient.ProbeOutcome {
            CWAClient.outcome(ofOptions: HTTPResponse(statusCode: status, headers: allow.map { ["Allow": $0] } ?? [:], body: Data(), url: url))
        }
        #expect(options("POST, HEAD, GET, OPTIONS") == .present)
        #expect(options("HEAD, GET, OPTIONS") == .absent)
        #expect(options("OPTIONS, post") == .present)
        #expect(options(nil) == .unknown)

        func read(_ status: Int, location: String? = nil, body: String = "", expecting: HTTPRequest.Expectation, path: String = "/opds/magicshelfindex") -> CWAClient.ProbeOutcome {
            CWAClient.outcome(ofRead: HTTPResponse(statusCode: status, headers: location.map { ["Location": $0] } ?? [:],
                                                   body: Data(body.utf8), url: url), path: path, expecting: expecting)
        }
        #expect(read(308, location: "http://cwa.test/opds/magicshelfindex/", expecting: .xml) == .absent)
        #expect(read(308, location: "/prefix/opds/magicshelfindex/", expecting: .xml) == .absent)
        #expect(read(302, location: "/elsewhere", expecting: .xml) == .unknown)
        #expect(read(200, body: "<?xml version=\"1.0\"?><feed/>", expecting: .xml) == .present)
        #expect(read(200, body: "<html><title>Books</title></html>", expecting: .xml) == .unknown, "the library page is not the feed")
        #expect(read(200, body: "<html></html>", expecting: .json, path: "/duplicates/status") == .unknown)
        #expect(read(200, body: "{\"count\": 0}", expecting: .json, path: "/duplicates/status") == .present)
    }

    @Test func absencesAreObserved() async throws {
        server.mutate { server in
            server.features = .init(singleFieldEdits: false, toggleRoutes: false, opds: false, magicShelves: false,
                                    bookDetailsRoute: false, koboSync: false, cwaAdminRoutes: false, metadataProviders: false)
        }
        let client = try makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        let found = try await client.probeCapabilities(version: Self.version, permissions: Self.admin, sampleBookUUID: "uuid-2")
        #expect(found.isComplete)
        #expect(found.singleFieldEdits == false && found.toggleRoutes == false)
        #expect(found.opdsFeeds == false && found.magicShelves == false && found.bookDetailsRoute == false)
        #expect(found.koboSync == false && found.cwaAdminRoutes == false && found.metadataProviders == false)
    }

    @Test func adminRoutesAreNotAskedForOtherAccountsNorFeedsWithoutBasic() async throws {
        let client = try makeClient(basic: .unavailable)
        try await client.login(Credentials(username: "editor", password: "secret"))
        let found = try await client.probeCapabilities(version: Self.version, permissions: Self.editor, sampleBookUUID: "uuid-2")
        #expect(found.cwaAdminRoutes == nil && found.opdsFeeds == nil && found.bookDetailsRoute == nil && found.magicShelves == nil)
        #expect(found.uploads == false)
        #expect(!server.requestLog.contains { $0.contains("/duplicates") || $0.contains("/opds") || $0.contains("/ajax/book/") })
    }

    @Test func aNetworkFailureLeavesItUnknownAndIncomplete() {
        #expect(CWAClient.outcome(of: .network(.init(code: -1001, description: "timed out"))) == .unknown)
        #expect(CWAClient.outcome(of: .server(status: 404, message: nil)) == .absent)
        #expect(CWAClient.outcome(of: .server(status: 500, message: nil)) == .unknown)
    }

    @Test func routesFollowTheCapabilities() async throws {
        let client = try makeClient()
        #expect(client.supportsFeeds && client.supportsDetailsRoute)
        client.capabilities = ServerCapabilities(serverVersion: "CWA/v4.1.0", bookDetailsRoute: false, opdsFeeds: false)
        #expect(!client.supportsFeeds && !client.supportsDetailsRoute)
        // A copy of the client (made from the same session) sees the same capabilities.
        #expect(!CWAClient(session: client.session).supportsFeeds)

        client.capabilities = ServerCapabilities(serverVersion: "CWA/v4.1.0", magicShelves: false)
        try await client.login(Credentials(username: "editor", password: "secret"))
        let shelves = try await client.shelves()
        #expect(shelves.isEmpty)
        #expect(!server.requestLog.contains("GET /opds/magicshelfindex"), "a server without magic shelves is not asked")
    }

    @Test func needsProbeWhenTheVersionChangesOrAProbeFailed() {
        let probed = ServerCapabilities(serverVersion: "CWA/v4.0.8")
        #expect(!probed.needsProbe(for: ServerVersion("CWA/v4.0.8")!))
        #expect(probed.needsProbe(for: ServerVersion("CWA/v4.0.9")!))
        var incomplete = probed
        incomplete.isComplete = false
        #expect(incomplete.needsProbe(for: ServerVersion("CWA/v4.0.8")!))
        #expect(ServerCapabilities.unknown.needsProbe(for: ServerVersion("CWA/v4.0.8")!))
    }

    @Test func roundTripsThroughCodable() throws {
        let value = ServerCapabilities(serverVersion: "CWA/v4.1.0", probedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                       singleFieldEdits: true, toggleRoutes: false, magicShelves: nil)
        let decoded = try JSONDecoder().decode(ServerCapabilities.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
    }

    // MARK: - Value routes for read/archived (CWA 4.0.8 toggles)

    @Test func theValueRouteRequest() {
        let request = CWAClient.editBookStateRequest(.isArchived, bookID: 7, value: false)
        #expect(request.method == .post && request.path == "/ajax/editbooks/is_archived")
        #expect(request.body == .form([FormField("pk", "7"), FormField("value", "False")]))
        #expect(CWAClient.editBookStateRequest(.readStatus, bookID: 7, value: true).path == "/ajax/editbooks/read_status")
    }

    /// Sent only when the state differs, a value lands on the requested state with the 4.0.8
    /// toggle bug and without it; sent blindly, it does not on 4.0.8.
    @Test(arguments: [true, false])
    func valuesSentOnlyOnADifferenceLandEitherWay(toggles: Bool) async throws {
        server.mutate { $0.stateValueRoutesToggle = toggles }
        let client = try makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        try await client.editBookState(.isArchived, bookID: 2, value: true) // differs: false → true
        #expect(server.bookIsArchived)
        try await client.editBookState(.isArchived, bookID: 2, value: false) // differs: true → false
        #expect(!server.bookIsArchived)
        try await client.editBookState(.readStatus, bookID: 2, value: true) // never read → read
        #expect(server.bookIsRead)
        try await client.editBookState(.readStatus, bookID: 2, value: false)
        #expect(!server.bookIsRead)
        // Blind "False" to a book that is not archived: 4.0.8 archives it.
        try await client.editBookState(.isArchived, bookID: 2, value: false)
        #expect(server.bookIsArchived == toggles)
    }

    // MARK: - Half stars in the edit form

    /// CWA 4.0.8's form shows "3" for 3.5 stars; a server that fixed the template shows "3.5".
    @Test func theFormRatingAgreesTruncatedOrExact() {
        #expect(FullFormProtector.formRatingAgrees("3", with: 7))
        #expect(FullFormProtector.formRatingAgrees("3.5", with: 7))
        #expect(FullFormProtector.formRatingAgrees("4", with: 8))
        #expect(FullFormProtector.formRatingAgrees("", with: nil))
        #expect(FullFormProtector.formRatingAgrees("0", with: 1), "half a star truncates to none")
        #expect(!FullFormProtector.formRatingAgrees("2", with: 7))
        #expect(!FullFormProtector.formRatingAgrees("4", with: 7))
        #expect(!FullFormProtector.formRatingAgrees("three", with: 6))
    }

    // MARK: - Write access by version

    @Test func writeAccessByVersion() {
        let tested = ServerVersion("CWA/v4.0.8")!
        let newer = ServerVersion("CWA/v4.1.0")!
        let newest = ServerVersion("CWA/v4.2.0")!
        let major = ServerVersion("CWA/v6.0.0")!
        #expect(WriteAccessPolicy.decide(version: tested, grant: nil) == .allowed)
        #expect(WriteAccessPolicy.decide(version: nil, grant: nil) == .versionUnknown)
        #expect(WriteAccessPolicy.decide(version: newer, grant: nil) == .needsGrant(version: newer, previousGrant: nil))
        let grant = WriteAccessGrant(version: "4.1.0")
        #expect(WriteAccessPolicy.decide(version: newer, grant: grant) == .allowed)
        #expect(WriteAccessPolicy.decide(version: newest, grant: grant) == .needsGrant(version: newest, previousGrant: "4.1.0"),
                "a changed version asks again")
        #expect(WriteAccessPolicy.decide(version: major, grant: WriteAccessGrant(version: "6.0.0")) == .unsupported(major),
                "another major is never writable, grant or not")
        #expect(WriteAccessPolicy.blockReason(version: newer, grant: nil)?.contains("4.1.0") == true)
        #expect(WriteAccessPolicy.blockReason(version: tested, grant: nil) == nil)
    }

    /// NextGen ships several patch releases a day: a grant covers its minor series, and never CWA.
    @Test func aNextGenGrantCoversItsMinorSeries() {
        let granted = ServerVersion("Calibre-Web-NextGen/v4.1.200")!
        let grant = WriteAccessGrant(version: granted.storageKey)
        let later = ServerVersion("Calibre-Web-NextGen/v4.1.201")!
        let nextSeries = ServerVersion("Calibre-Web-NextGen/v4.2.0")!
        let cwa = ServerVersion("CWA/v4.1.200")!
        #expect(WriteAccessPolicy.decide(version: later, grant: nil) == .needsGrant(version: later, previousGrant: nil))
        #expect(WriteAccessPolicy.decide(version: later, grant: grant) == .allowed)
        #expect(WriteAccessPolicy.decide(version: nextSeries, grant: grant) != .allowed)
        #expect(WriteAccessPolicy.decide(version: cwa, grant: grant) != .allowed)
        #expect(!WriteAccessGrant(version: "4.1.200").covers(granted), "a CWA grant does not cover NextGen")
    }

    /// Every version in `ServerVersion.testedVersions` is writable without a grant; versions the
    /// matrix found differences on (4.0.0) are not.
    @Test func everyTestedVersionIsWritableAndTheOthersAskFirst() {
        for version in ServerVersion.testedVersions {
            #expect(WriteAccessPolicy.decide(version: version, grant: nil) == .allowed, "\(version)")
        }
        let older = ServerVersion("CWA/v4.0.0")!
        #expect(WriteAccessPolicy.decide(version: older, grant: nil) == .needsGrant(version: older, previousGrant: nil))
        // A grant for an untested version is not needed after the server moves to a tested one.
        #expect(WriteAccessPolicy.decide(version: ServerVersion("CWA/v4.0.7")!, grant: WriteAccessGrant(version: "4.0.0")) == .allowed)
    }
}
