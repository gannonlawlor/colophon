import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import LibrarySync

/// The real client and sync engine fed altered and truncated versions of the recorded pages
/// (`Fixtures/cwa-4.0.8/`): a page that cannot be read must fail the sync, never read as "no
/// books" or "no shelves". Nothing may be written to the server and no local book or shelf
/// membership may be deleted (STATUS.md Phase 1 decision 10).
@Suite("fail safe: unreadable pages never delete local data")
struct FailSafeSyncTests {
    // MARK: - Recorded pages

    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // LibrarySyncTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // LibraryStore
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent() // repo
        .appendingPathComponent("Fixtures/cwa-4.0.8")

    static func fixture(_ path: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(path)) }

    /// The good answers: the editor's listing, the "new" feed, the shelf indexes and shelves.
    static func goodPages() throws -> [String: Data] {
        [
            "/ajax/listbooks": try fixture("listbooks/all_rows.json"),
            "/opds/new": try fixture("opds/opds_new_editor.xml"),
            "/opds/shelfindex": try fixture("shelves/opds_shelfindex_editor.xml"),
            "/opds/magicshelfindex": try fixture("shelves/opds_magicshelfindex.xml"),
            "/opds/shelf/1": try fixture("shelves/opds_shelf_1.xml"),
            "/opds/shelf/4": try fixture("shelves/opds_shelf_2.xml"),
        ]
    }

    /// Answers GETs from `pages` (404 otherwise) and records every request.
    final class Server: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _pages: [String: Data]
        private var _requests: [URLRequest] = []

        init(_ pages: [String: Data]) { _pages = pages }

        var requests: [URLRequest] { lock.withLock { _requests } }
        var writes: [String] {
            requests.filter { $0.httpMethod != "GET" }.map { "\($0.httpMethod ?? "?") \($0.url?.path ?? "")" }
        }
        func set(_ path: String, _ data: Data?) { lock.withLock { _pages[path] = data } }

        func send(_ request: URLRequest) async throws -> HTTPResponse {
            let url = request.url!
            let body = lock.withLock { () -> Data? in
                _requests.append(request)
                // CWA answers an unknown uuid with an empty body; details are not under test here.
                if request.httpMethod == "GET", url.path.hasPrefix("/ajax/book/") { return Data() }
                return request.httpMethod == "GET" ? _pages[url.path] : nil
            }
            // The recorded feeds are single pages: a later page is empty.
            if var later = body, url.path.hasPrefix("/opds"), let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value, Int(offset) ?? 0 > 0 {
                later = Data(FailSafeSyncTests.withoutEntries(String(decoding: later, as: UTF8.self)).utf8)
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/atom+xml"], body: later, url: url)
            }
            guard let body else { return HTTPResponse(statusCode: 404, headers: ["Content-Type": "text/html"], body: Data("<h1>404</h1>".utf8), url: url) }
            let type = url.path.hasPrefix("/opds") ? "application/atom+xml" : url.path == "/me" ? "text/html" : "application/json"
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": type], body: body, url: url)
        }
        func clearCookies() async {}
        func clearCookies(forHost host: String) async {}
        func addCookies(_ cookies: [HTTPCookie]) async {}
        func cookies(forHost host: String) async -> [HTTPCookie] { [] }
    }

    let server: Server
    let store: LibraryStore
    let engine: SyncEngine
    let books: Int
    let membership: [Int: [Int]]

    init() async throws {
        server = Server(try Self.goodPages())
        let session = CWASession(configuration: try ServerConfiguration(serverURL: "http://cwa.test"), transport: server,
                                 credentialProvider: StaticCredentialProvider(Credentials(username: "editor", password: "secret")))
        store = try LibraryStore.inMemory()
        engine = SyncEngine(remote: CWAClient(session: session), store: store)
        _ = try await engine.fullSync()
        try await engine.syncShelves()
        books = try store.totalBookCount()
        membership = [1: try store.shelfBookIDs(shelf: 1), 4: try store.shelfBookIDs(shelf: 4)]
    }

    func expectNothingLost(_ label: String) throws {
        #expect(try store.totalBookCount() == books, "\(label): local books kept")
        #expect(try store.shelfBookIDs(shelf: 1) == membership[1], "\(label): shelf 1 kept")
        #expect(try store.shelfBookIDs(shelf: 4) == membership[4], "\(label): shelf 4 kept")
        #expect(try store.shelves().filter { $0.kind == .regular }.count == 2, "\(label): shelves kept")
        #expect(server.writes.isEmpty, "\(label): nothing sent but reads: \(server.writes)")
    }

    // MARK: - Altered pages

    static func withoutEntries(_ feed: String) -> String {
        feed.replacingOccurrences(of: #"<entry>[\s\S]*</entry>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<link[^>]*rel="next"[^>]*/>"#, with: "", options: .regularExpression)
    }

    static func truncated(_ data: Data) -> Data { data.prefix(data.count / 2) }

    static func listing(_ change: (inout [String: Any]) -> Void) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: fixture("listbooks/all_rows.json")) as? [String: Any])
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    @Test func theBaselineSyncedSomething() throws {
        #expect(books == 34)
        #expect(membership[1]?.isEmpty == false)
        #expect(server.writes.isEmpty)
    }

    @Test(arguments: ["truncated", "no total", "no rows", "rows of another shape", "total below the rows", "an error page"])
    func anUnreadableListingFailsTheSync(_ variant: String) async throws {
        let page: Data = switch variant {
        case "truncated": Self.truncated(try Self.fixture("listbooks/all_rows.json"))
        case "no total": try Self.listing { $0["total"] = nil; $0["totalNotFiltered"] = nil }
        case "no rows": try Self.listing { $0["rows"] = nil }
        case "rows of another shape": try Self.listing { $0["rows"] = ($0["rows"] as? [[String: Any]])?.map { row in
            var row = row; row["id"] = nil; row["book_id"] = 1; return row } }
        case "total below the rows": try Self.listing { $0["total"] = 3 }
        default: Data("<html><body><h1>Wartungsarbeiten</h1></body></html>".utf8)
        }
        server.set("/ajax/listbooks", page)
        await #expect(throws: (any Error).self, "\(variant)") { _ = try await engine.fullSync() }
        try expectNothingLost(variant)
    }

    @Test func anEmptyListingDoesNotEmptyTheLibrary() async throws {
        // A well-formed but empty answer (e.g. a filter the server applied by mistake) while
        // the "new" feed still lists books: nothing is deleted.
        server.set("/ajax/listbooks", try Self.listing { $0["rows"] = [[String: Any]](); $0["total"] = 0; $0["totalNotFiltered"] = 0 })
        let report = try await engine.fullSync()
        #expect(!report.deletionApplied)
        try expectNothingLost("empty listing")
    }

    @Test func aLibraryEmptiedOnTheServerIsEmptiedLocally() async throws {
        // Both answers agree: the library really is empty.
        server.set("/ajax/listbooks", try Self.listing { $0["rows"] = [[String: Any]](); $0["total"] = 0; $0["totalNotFiltered"] = 0 })
        let feed = String(decoding: try Self.fixture("opds/opds_new_editor.xml"), as: UTF8.self)
        let empty = feed.replacingOccurrences(of: #"<entry>[\s\S]*</entry>"#, with: "", options: .regularExpression)
        server.set("/opds/new", Data(empty.utf8))
        let report = try await engine.fullSync()
        #expect(report.deletionApplied)
        #expect(try store.totalBookCount() == 0)
        #expect(server.writes.isEmpty)
    }

    @Test(arguments: ["truncated feed", "entry without a book id", "not a feed", "missing"])
    func anUnreadableShelfFeedKeepsTheMembership(_ variant: String) async throws {
        let feed = try Self.fixture("shelves/opds_shelf_1.xml")
        switch variant {
        case "truncated feed": server.set("/opds/shelf/1", Self.truncated(feed))
        case "entry without a book id":
            var text = String(decoding: feed, as: UTF8.self)
            let entry = try #require(text.range(of: "<entry>"))
            let id = try #require(text.range(of: #"<id>urn:uuid:[^<]+</id>"#, options: .regularExpression, range: entry.upperBound..<text.endIndex))
            text.replaceSubrange(id, with: "<id>tag:changed</id>")
            server.set("/opds/shelf/1", Data(text.utf8))
        case "not a feed": server.set("/opds/shelf/1", Data("<html><body>Login</body></html>".utf8))
        default: server.set("/opds/shelf/1", nil)
        }
        await #expect(throws: (any Error).self, "\(variant)") { try await engine.syncShelves() }
        try expectNothingLost(variant)
    }

    @Test func anEmptyShelfIndexThatTheSidebarContradictsKeepsTheShelves() async throws {
        let index = String(decoding: try Self.fixture("shelves/opds_shelfindex_editor.xml"), as: UTF8.self)
        server.set("/opds/shelfindex", Data(index.replacingOccurrences(of: #"<entry>[\s\S]*</entry>"#, with: "", options: .regularExpression).utf8))
        let magic = String(decoding: try Self.fixture("shelves/opds_magicshelfindex.xml"), as: UTF8.self)
        server.set("/opds/magicshelfindex", Data(magic.replacingOccurrences(of: #"<entry>[\s\S]*</entry>"#, with: "", options: .regularExpression).utf8))
        server.set("/me", try Self.fixture("locale/me_editor_de.html"))
        await #expect(throws: (any Error).self) { try await engine.syncShelves() }
        try expectNothingLost("empty shelf index")
    }

    @Test func aShelfIndexEntryThatCannotBeReadKeepsTheShelves() async throws {
        let index = String(decoding: try Self.fixture("shelves/opds_shelfindex_editor.xml"), as: UTF8.self)
        server.set("/opds/shelfindex", Data(index.replacingOccurrences(of: "/opds/shelf/4", with: "/opds/regal/4").utf8))
        await #expect(throws: (any Error).self) { try await engine.syncShelves() }
        try expectNothingLost("unreadable shelf entry")
    }
}
