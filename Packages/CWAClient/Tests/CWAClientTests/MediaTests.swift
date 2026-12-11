import Foundation
import Testing
@testable import CWAClient

@Suite("covers and downloads")
struct MediaTests {
    let server = FakeCWAServer()
    let config: ServerConfiguration

    init() throws {
        config = try ServerConfiguration(serverURL: "http://cwa.test", customHeaders: [CustomHeader(name: "X-Gateway", value: "g")])
    }

    func makeClient(limiter: LoginRateLimiter = LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10))) -> CWAClient {
        CWAClient(session: CWASession(
            configuration: config, transport: server.transport,
            credentialProvider: StaticCredentialProvider(Credentials(username: "editor", password: "secret")), rateLimiter: limiter
        ))
    }

    @Test func resolutionForDisplaySize() {
        #expect(CoverResolution.fitting(pointWidth: 44, scale: 3) == .small)
        #expect(CoverResolution.fitting(pointWidth: 110, scale: 3) == .large, "330 px needs more than md's 324")
        #expect(CoverResolution.fitting(pointWidth: 100, scale: 3) == .medium)
        #expect(CoverResolution.fitting(pointWidth: 140, scale: 2) == .medium)
        #expect(CoverResolution.fitting(pointWidth: 220, scale: 3) == .original)
        #expect(CoverResolution.fitting(pointWidth: 50, scale: 0) == .small)
    }

    @Test func coverGoesThroughTheSessionWithHeaders() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        let data = try await client.coverData(bookID: 2, resolution: .medium)
        #expect(String(decoding: data, as: UTF8.self) == "WEBP/cover/2/md")
        let request = try #require(server.transport.requests.last)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == ServerConfiguration.defaultUserAgent)
        #expect(request.value(forHTTPHeaderField: "X-Gateway") == "g")
        #expect(request.httpShouldHandleCookies)
    }

    @Test func svgPlaceholderIsNotACover() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        await #expect(throws: CWAError.self) { try await client.coverData(bookID: 99, resolution: .small) }
    }

    @Test func manyCoversOnAnExpiredSessionShareOneLogin() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        server.expireSession()
        try await withThrowingTaskGroup(of: Data.self) { group in
            for id in 1...20 {
                group.addTask { try await client.coverData(bookID: id, resolution: .small) }
            }
            for try await data in group { #expect(!data.isEmpty) }
        }
        #expect(server.loginPostCount == 2, "the explicit login plus exactly one silent re-login")
    }

    @Test func rateLimitedReloginFailsFastForOtherCovers() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        server.expireSession()
        server.mutate { $0.serverRateLimited = true }
        for id in 1...10 {
            await #expect(throws: CWAError.self) { try await client.coverData(bookID: id, resolution: .small) }
        }
        #expect(server.loginPostCount == 2, "one explicit, one refused silent attempt; no more")
        #expect(server.transport.paths(method: "GET").filter { $0 == "/login" }.count == 2, "later covers do not even fetch the login page")
    }

    @Test func downloadNamesTheFileAndReportsProgress() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        let reported = Reported()
        let book = try await client.downloadBook(bookID: 2, format: "EPUB", fallbackName: "Pride") { received, expected in
            reported.add(received, expected)
        }
        defer { try? FileManager.default.removeItem(at: book.fileURL.deletingLastPathComponent()) }
        #expect(book.fileURL.lastPathComponent == "Pride_and_Prejudice.epub")
        #expect(book.byteCount == 4_096)
        #expect(try Data(contentsOf: book.fileURL).count == 4_096)
        #expect(reported.last?.0 == 4_096)
        #expect(server.transport.paths().last == "/download/2/epub", "format is lower-cased")
    }

    @Test func downloadWithoutFileNameUsesTheTitle() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        let book = try await client.downloadBook(bookID: 3, format: "epub", fallbackName: "Emma: A Novel / Vol 1")
        defer { try? FileManager.default.removeItem(at: book.fileURL.deletingLastPathComponent()) }
        #expect(book.fileURL.lastPathComponent == "Emma - A Novel - Vol 1.epub")
    }

    @Test func downloadRenewsAnExpiredSession() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        server.expireSession()
        let book = try await client.downloadBook(bookID: 2, format: "epub", fallbackName: "x")
        defer { try? FileManager.default.removeItem(at: book.fileURL.deletingLastPathComponent()) }
        #expect(book.byteCount == 4_096)
        #expect(server.loginPostCount == 2)
    }

    @Test func downloadErrorsAreTyped() async throws {
        let client = makeClient()
        try await client.login(Credentials(username: "editor", password: "secret"))
        await #expect(throws: CWAError.forbidden) {
            _ = try await client.downloadBook(bookID: 4, format: "epub", fallbackName: "x")
        }
    }

    @Test func contentDispositionFilenames() {
        #expect(ContentDisposition.filename("attachment; filename=Pride.epub") == "Pride.epub")
        #expect(ContentDisposition.filename(#"attachment; filename="A \"B\".epub""#) == #"A "B".epub"#)
        #expect(ContentDisposition.filename("attachment; filename=Don.epub; filename*=UTF-8''Don%20Quijote%20%C3%B1.epub") == "Don Quijote ñ.epub")
        #expect(ContentDisposition.filename("attachment; filename=../../etc/passwd") == "passwd")
        #expect(ContentDisposition.filename("attachment; filename=..") == nil)
        #expect(ContentDisposition.filename("inline") == nil)
        #expect(CWAClient.filename("Emma: A Novel", format: "EPUB") == "Emma - A Novel.epub")
    }

    /// Long non-Latin titles (docs/COMPATIBILITY.md "Library shapes"): file names stay within the
    /// file system's 255 bytes, cut at whole characters, keeping the extension.
    @Test func longFileNamesAreCutToFitTheFileSystem() throws {
        let chinese = String(repeating: "红楼梦", count: 60)
        let fallback = CWAClient.filename(chinese, format: "EPUB")
        #expect(fallback.utf8.count <= 200)
        #expect(fallback.hasSuffix(".epub"))
        #expect(fallback.hasPrefix("红楼梦红楼梦"))
        let encoded = try #require((chinese + ".pdf").addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let served = try #require(ContentDisposition.filename("attachment; filename=book.pdf; filename*=UTF-8''\(encoded)"))
        #expect(served.utf8.count <= 200)
        #expect(served.hasSuffix(".pdf"))
        let decomposed = String(repeating: "Zoë ".decomposedStringWithCanonicalMapping, count: 80) + ".cbz"
        let cut = ContentDisposition.capped(decomposed)
        #expect(cut.utf8.count <= 200 && cut.hasSuffix(".cbz"))
        #expect(ContentDisposition.capped("Short.epub") == "Short.epub")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fallback)
        try Data("x".utf8).write(to: url)
        try FileManager.default.removeItem(at: url)
    }

    @Test func shelfPagingFollowsNextLinksDespiteTheServersRounding() async throws {
        let client = makeClient()
        server.mutate { $0.shelfSeven = ["u1"] }
        let one = try await client.shelfBooks(RemoteShelf(id: 7, kind: .regular, name: "S", isPublic: false))
        #expect(one.map(\.uuid) == ["u1"], "offset 1 would round down to 0 and repeat the book")
        server.mutate { $0.shelfSeven = (1...5).map { "u\($0)" }; $0.booksPerPage = 2; $0.opdsShelfOffsets = [] }
        let five = try await client.shelfBooks(RemoteShelf(id: 7, kind: .regular, name: "S", isPublic: false))
        #expect(five.map(\.uuid) == ["u1", "u2", "u3", "u4", "u5"])
        #expect(server.opdsShelfOffsets == [0, 2, 4])
    }
}

/// Collects progress callbacks from any thread.
final class Reported: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(Int64, Int64?)] = []
    func add(_ received: Int64, _ expected: Int64?) { lock.withLock { values.append((received, expected)) } }
    var last: (Int64, Int64?)? { lock.withLock { values.last } }
}
