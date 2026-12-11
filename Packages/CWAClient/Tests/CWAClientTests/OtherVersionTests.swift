import Foundation
import Testing
@testable import CWAClient

/// Pages of other CWA versions that differ from 4.0.8 (recorded by the version matrix,
/// `test-server/record_version_fixtures.py`; docs/COMPATIBILITY.md), and how the client reads them.
@Suite("other CWA versions")
struct OtherVersionTests {
    /// Answers `/health`, `/me` and `/book/2` with CWA 3.1.4's recorded pages.
    func client314(bookPage: String) throws -> CWAClient {
        let health = try JSONSerialization.data(withJSONObject: try #require(
            JSONSerialization.jsonObject(with: Data(try Fixtures.text("health.json", version: "3.1.4").utf8)) as? [String: Any])["body"]!)
        let me = try Fixtures.text("me_editor.html", version: "3.1.4")
        let book = try Fixtures.text(bookPage, version: "3.1.4")
        let transport = StubTransport { request in
            switch request.url?.path {
            case "/health": .json(health, status: 503)
            case "/me": .html(me)
            case "/book/2": .html(book)
            default: .html("<title>404</title>", status: 404)
            }
        }
        let config = try ServerConfiguration(serverURL: "http://cwa.test", customHeaders: [])
        return CWAClient(session: CWASession(configuration: config, transport: transport, credentialProvider: nil))
    }

    /// 3.1.4's `/health` always answers 503 "degraded" (it joins the library path and
    /// "metadata.db" without a slash); the version is still read, so sign-in can say why it refuses.
    @Test func cwa314HealthNamesItsVersionDespiteTheDegradedStatus() async throws {
        let version = try await client314(bookPage: "book_detail_editor.html").serverVersion()
        #expect(version == ServerVersion("CWA/V3.1.4"))
        #expect(version.major == 3)
    }

    /// 3.1.4's layout has no `cwaUserData.canEditBooks`; its book page shows the Edit button
    /// only for the edit role.
    @Test func cwa314EditRoleComesFromTheBookPage() async throws {
        let me = try HTMLPageParser().parse(try Fixtures.text("me_editor.html", version: "3.1.4"))
        #expect(me.layoutRoles.isLayoutPage)
        #expect(me.layoutRoles.canEdit == nil)
        #expect(!me.layoutRoles.canUpload, "uploads are off server-wide by default on 3.1.4")
        #expect(try HTMLPageParser().parse(try Fixtures.text("book_detail_editor.html", version: "3.1.4")).bookPageRoles.hasEditButton)
        #expect(try !HTMLPageParser().parse(try Fixtures.text("book_detail_probe.html", version: "3.1.4")).bookPageRoles.hasEditButton)

        let editor = try await client314(bookPage: "book_detail_editor.html").serverInfo(sampleBookID: 2)
        #expect(editor.permissions.canEdit)
        #expect(editor.version.compatibility == .unsupported)
        let probe = try await client314(bookPage: "book_detail_probe.html").serverInfo(sampleBookID: 2)
        #expect(!probe.permissions.canEdit)
        // Without a book page the role cannot be told: the safe side.
        #expect(try await !client314(bookPage: "book_detail_editor.html").serverInfo().permissions.canEdit)
    }

    /// 4.0.0's book page carries no `data-uuid` (it arrived with the 4.0.3 redesign), so the
    /// book-page fallback of a browser sign-in finds no details there; its layout already has
    /// the edit flag, and the version is a 4.x one that connects read-only.
    @Test func cwa400BookPageHasNoUUIDButTheLayoutHasTheEditFlag() throws {
        #expect(try BookPageParser.details(try Fixtures.text("book_detail_editor.html", version: "4.0.0"), bookID: 2) == nil)
        let me = try HTMLPageParser().parse(try Fixtures.text("me_editor.html", version: "4.0.0"))
        #expect(me.layoutRoles.canEdit == true)
        let health = try #require(JSONSerialization.jsonObject(
            with: Data(try Fixtures.text("health.json", version: "4.0.0").utf8)) as? [String: Any])
        let body = try #require(health["body"] as? [String: Any])
        let raw = try #require(body["version"] as? String)
        let version = try #require(ServerVersion(raw))
        #expect(version.major == 4 && version.compatibility == .untested)
    }

    /// 4.x layouts carry the flag; the 4.x book page has no Edit button with that id, and the
    /// flag decides.
    @Test func cwa408KeepsReadingTheLayoutFlag() throws {
        let page = try HTMLPageParser().parse(try Fixtures.text("send/book_detail_editor.html"))
        #expect(!page.bookPageRoles.hasEditButton)
        #expect(page.layoutRoles.canEdit == true)
    }

    /// A server without Magic Shelves (CWA 3.x) answers the magic index with a redirect to the
    /// trailing-slash path. The shelf sync runs before the first capability probe, so it reads that
    /// as "none" instead of failing; any other redirect stays an error.
    @Test func noMagicShelvesBeforeTheFirstProbe() async throws {
        let index = try Fixtures.data("shelves/opds_shelfindex_editor.xml")
        func client(magicLocation: String) throws -> CWAClient {
            let transport = StubTransport { request in
                switch request.url?.path {
                case "/opds/shelfindex": HTTPResponse(statusCode: 200, headers: ["content-type": "application/atom+xml"], body: index, url: request.url!)
                case "/opds/magicshelfindex": HTTPResponse(statusCode: 308, headers: ["Location": magicLocation], body: Data(), url: request.url!)
                default: .html("<title>404</title>", status: 404)
                }
            }
            let config = try ServerConfiguration(serverURL: "http://cwa.test", customHeaders: [])
            return CWAClient(session: CWASession(configuration: config, transport: transport,
                                                 credentialProvider: StaticCredentialProvider(Credentials(username: "editor", password: "x"))))
        }
        let shelves = try await client(magicLocation: "http://cwa.test/opds/magicshelfindex/").shelves()
        #expect(!shelves.isEmpty)
        #expect(shelves.allSatisfy { $0.kind == .regular })
        await #expect(throws: CWAError.self) {
            _ = try await client(magicLocation: "http://cwa.test/somewhere-else").shelves()
        }
    }
}

