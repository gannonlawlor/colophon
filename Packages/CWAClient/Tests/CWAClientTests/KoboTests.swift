import Foundation
import Testing
@testable import CWAClient

@Suite("Kobo reading state")
struct KoboTests {
    static let uuid = "b2f72b74-d029-4f30-b760-589cdab84ef1"
    static let token = "0123456789abcdef0123456789abcdef"

    func makeClient(_ handler: @escaping StubTransport.Handler) throws -> (CWAClient, StubTransport) {
        let transport = StubTransport(handler)
        let config = try ServerConfiguration(serverURL: "http://cwa.test", customHeaders: [])
        let client = CWAClient(session: CWASession(configuration: config, transport: transport, credentialProvider: nil))
        return (client, transport)
    }

    // MARK: Parsing

    @Test func parsesRecordedReadingState() throws {
        let state = try #require(try KoboStateParser.parse(Fixtures.data("kobo/state_reading.json"), uuid: Self.uuid))
        #expect(state.status == .reading)
        #expect(state.timesStartedReading == 1)
        #expect(state.bookmark.progressPercent == 38)
        #expect(state.bookmark.contentSourceProgressPercent == 75)
        #expect(state.bookmark.location == KoboLocation(value: "kobo.3.1", source: "OEBPS/801687786609727734_158-h-28.htm.xhtml"))
        #expect(state.bookmark.location?.isKoboSpan == true)
        #expect(state.hasPosition)
        let expected = try Date("2026-12-10T21:00:04Z", strategy: .iso8601)
        #expect(state.priorityTimestamp == expected)
        #expect(state.lastModified == expected)
    }

    @Test func freshEmptyStateHasNoPosition() throws {
        let state = try #require(try KoboStateParser.parse(Fixtures.data("kobo/state_empty.json"), uuid: Self.uuid))
        #expect(state.status == .readyToRead)
        #expect(!state.hasPosition, "the row a first GET creates is not a position at the start")
    }

    @Test func stateForAnotherBookIsIgnored() throws {
        #expect(try KoboStateParser.parse(Fixtures.data("kobo/state_reading.json"), uuid: "other") == nil)
    }

    @Test func updateBodyHasEveryRequiredKey() throws {
        let update = KoboStateUpdate(bookUUID: Self.uuid, progressPercent: 41.23456, contentSourceProgressPercent: 120,
                                     location: KoboLocation(value: "kobo.7.2", source: "OEBPS/ch3.xhtml"), status: .reading)
        let object = try #require(try JSONSerialization.jsonObject(with: update.jsonBody()) as? [String: Any])
        let state = try #require((object["ReadingStates"] as? [[String: Any]])?.first)
        #expect(state["EntitlementId"] as? String == Self.uuid)
        #expect((state["Statistics"] as? [String: Any])?.isEmpty == true)
        #expect((state["StatusInfo"] as? [String: Any])?["Status"] as? String == "Reading")
        let bookmark = try #require(state["CurrentBookmark"] as? [String: Any])
        #expect(bookmark["ProgressPercent"] as? Double == 41.23)
        #expect(bookmark["ContentSourceProgressPercent"] as? Double == 100, "clamped to 100")
        let location = try #require(bookmark["Location"] as? [String: Any])
        #expect(location["Value"] as? String == "kobo.7.2")
        #expect(location["Type"] as? String == "KoboSpan")
        #expect(location["Source"] as? String == "OEBPS/ch3.xhtml")
    }

    @Test func updateWithoutLocationStillSendsBothPercentages() throws {
        let update = KoboStateUpdate(bookUUID: Self.uuid, progressPercent: .nan, contentSourceProgressPercent: 3, location: nil, status: .finished)
        let text = String(decoding: try update.jsonBody(), as: UTF8.self)
        #expect(text.contains("\"ProgressPercent\":0"))
        #expect(text.contains("\"ContentSourceProgressPercent\":3"))
        #expect(!text.contains("Location"))
        #expect(text.contains("Finished"))
    }

    // MARK: Tokens

    @Test func tokenFromPastedText() {
        #expect(KoboToken.parse(Self.token) == Self.token)
        #expect(KoboToken.parse("  \(Self.token)\n") == Self.token)
        #expect(KoboToken.parse("api_endpoint=https://books.example.ts.net/kobo/\(Self.token)") == Self.token)
        #expect(KoboToken.parse("https://books.example.ts.net/kobo/\(Self.token)/v1/library/sync") == Self.token)
        #expect(KoboToken.parse("not a token") == nil)
        #expect(KoboToken.parse("abc") == nil)
    }

    @Test func tokenFromRecordedPages() throws {
        #expect(KoboToken.fromTokenPage(try Fixtures.text("kobo/token_page_localhost.html")) == Self.token)
        #expect(KoboToken.fromTokenPage(try Fixtures.text("kobo/token_page_remote.html")) == Self.token)
        #expect(KoboToken.fromTokenPage("<div>nothing</div>") == nil)
        #expect(KoboToken.tokenPagePath(inProfilePage: try Fixtures.text("kobo/me_kobo_link.html")) == "/kobo_auth/generate_auth_token/3")
        #expect(KoboToken.tokenPagePath(inProfilePage: "<html></html>") == nil)
    }

    // MARK: Routes

    @Test func readingStateIsReadWithoutCookies() async throws {
        let body = try Fixtures.data("kobo/state_reading.json")
        let (client, transport) = try makeClient { request in .json(body, url: request.url!) }
        let state = try await client.koboReadingState(token: Self.token, bookUUID: Self.uuid)
        #expect(state?.bookmark.location?.value == "kobo.3.1")
        let request = try #require(transport.requests.first)
        #expect(request.url?.path == "/kobo/\(Self.token)/v1/library/\(Self.uuid)/state")
        #expect(request.httpMethod == "GET")
        #expect(!request.httpShouldHandleCookies, "the Kobo route signs the token's user in; it must not touch the session")
        #expect(transport.paths().allSatisfy { !$0.hasSuffix("/v1/library/sync") })
    }

    @Test func updateIsAPutWithJSONAndNoCookies() async throws {
        let answer = try Fixtures.data("kobo/state_put_response.json")
        let (client, transport) = try makeClient { request in .json(answer, url: request.url!) }
        try await client.updateKoboReadingState(token: Self.token, update: KoboStateUpdate(
            bookUUID: Self.uuid, progressPercent: 12, contentSourceProgressPercent: 50, location: nil, status: .reading))
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true)
        #expect(!request.httpShouldHandleCookies)
        #expect(request.value(forHTTPHeaderField: "X-CSRFToken") == nil, "the route is CSRF-exempt; no /me round trip")
        #expect(transport.requests.count == 1)
    }

    @Test func refusedTokenIsReported() async throws {
        let (client, _) = try makeClient { request in .html("<title>401</title>", status: 401, url: request.url!) }
        await #expect(throws: KoboSyncError.invalidToken) {
            _ = try await client.koboReadingState(token: Self.token, bookUUID: Self.uuid)
        }
    }

    @Test func unknownBookHandedToTheKoboStoreIsNil() async throws {
        let (client, _) = try makeClient { request in .redirect(to: "https://storeapi.kobo.com/v1/library/x/state", url: request.url!) }
        #expect(try await client.koboReadingState(token: Self.token, bookUUID: Self.uuid) == nil)
    }

    @Test func missingKoboRoutesMeanSyncIsOff() async throws {
        let (client, _) = try makeClient { request in .html("<title>404</title>", status: 404, url: request.url!) }
        await #expect(throws: KoboSyncError.syncDisabled) {
            _ = try await client.koboReadingState(token: Self.token, bookUUID: Self.uuid)
        }
    }

    @Test func tokenIsReadFromTheCreateViewPage() async throws {
        let me = """
        <html><body><a id="top_user" href="/me">me</a><form><input type="hidden" name="csrf_token" value="c"></form>
        \(try Fixtures.text("kobo/me_kobo_link.html"))</body></html>
        """
        let page = try Fixtures.text("kobo/token_page_remote.html")
        let (client, transport) = try makeClient { request in
            switch request.url!.path {
            case "/health": .json(Data(#"{"status": "ok", "version": "CWA/v4.0.8"}"#.utf8), url: request.url!)
            case "/me": .html(me, url: request.url!)
            case "/kobo_auth/generate_auth_token/3": .html(page, url: request.url!)
            default: .html("<title>404</title>", status: 404, url: request.url!)
            }
        }
        #expect(try await client.koboAuthToken() == Self.token)
        #expect(transport.paths(method: "POST").isEmpty, "never deletes or regenerates a token")
    }

    @Test func noCreateViewLinkMeansSyncIsOff() async throws {
        let (client, _) = try makeClient { request in
            request.url!.path == "/health"
                ? .json(Data(#"{"status": "ok", "version": "CWA/v4.0.7"}"#.utf8), url: request.url!)
                : .html("<html><body><a id=\"top_user\" href=\"/me\">me</a></body></html>", url: request.url!)
        }
        await #expect(throws: KoboSyncError.syncDisabled) { _ = try await client.koboAuthToken() }
    }

    /// CWA up to 4.0.6 converts every book to KEPUB when the token page is rendered
    /// (docs/COMPATIBILITY.md): the client reads the version first and never opens the page there.
    @Test func theTokenPageIsNotOpenedWhereItConvertsTheLibrary() async throws {
        for version in ["CWA/v4.0.6", "CWA/v4.0.0", "CWA/v3.1.4"] {
            let (client, transport) = try makeClient { request in
                request.url!.path == "/health"
                    ? .json(Data(#"{"status": "ok", "version": "\#(version)"}"#.utf8), url: request.url!)
                    : .html("<title>unexpected</title>", status: 500, url: request.url!)
            }
            await #expect(throws: KoboSyncError.tokenPageChangesLibrary(ServerVersion(version)!)) { _ = try await client.koboAuthToken() }
            #expect(transport.requests.map { $0.url!.path } == ["/health"], "\(version): only the version was read")
        }
        #expect(KoboToken.tokenPageIsReadOnly(on: ServerVersion("CWA/v4.0.7")!))
        #expect(KoboToken.tokenPageIsReadOnly(on: ServerVersion("CWA/v4.1.0")!))
        #expect(!KoboToken.tokenPageIsReadOnly(on: ServerVersion("CWA/v4.0.6")!))
        let message = KoboSyncError.tokenPageChangesLibrary(ServerVersion("CWA/v4.0.6")!).localizedDescription
        #expect(message.contains("4.0.6") && message.contains("Paste the token"))
    }
}
