import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import LibrarySync

/// The write self-check (`WriteSelfCheck`) against the live local test server (CWA 4.0.8), as the
/// `editor` account, on the book the app would choose (the oldest book without a series, Pride
/// and Prejudice in the seed). It must pass, write only the series number (twice), and leave the
/// book exactly as it was. `scripts/test-contract.sh` also compares `test-server/snapshot.py`
/// before and after this suite.
///
/// Reuses the CWAClient contract suite's editor session (`.cache/contract-cookies.plist`, same
/// User-Agent), so it normally does not sign in.
@Suite(
    "Write self-check (live local test server)",
    .serialized,
    .enabled(if: SelfCheckContract.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct WriteSelfCheckContractTests {
    @Test func passesAndLeavesTheBookAsItWas() async throws {
        let (client, log) = try SelfCheckContract.client()
        defer { SelfCheckContract.saveCookies() }
        _ = try await client.serverVersion() // as the app does on connecting: edits depend on the product

        // The book the app picks: chooseBook over a store holding the listing (dates added as the server has them).
        let store = try LibraryStore.inMemory()
        let listing = try await client.listBooks(offset: 0, limit: 500)
        try store.upsertBooks(listing.books.map(BookInput.init))
        let plan = try #require(WriteSelfCheck.chooseBook(in: store))
        #expect(!plan.hasSeries, "the seed has books without a series; the check must use one")
        #expect(plan.title == "Pride and Prejudice", "the oldest book without a series in the seed")

        let before = try await client.snapshot(bookID: plan.bookID, titleHints: [plan.title], includeForm: true)
        let beforeRow = try #require(try await client.book(id: plan.bookID, titleHints: [plan.title]))
        let start = log.all.count

        let outcome = await WriteSelfCheck(remote: client).run(plan)
        #expect(outcome == .passed, "\(outcome)")

        let sent = Array(log.all.dropFirst(start))
        let writes = sent.filter { !$0.hasPrefix("GET") }
        let write = client.usesJSONAPI ? "PATCH /api/v1/table/\(plan.bookID)" : "POST /ajax/editbooks/series_index"
        #expect(writes == [write, write],
                "the check writes the series number twice and nothing else: \(writes)")
        #expect(!sent.contains { $0.hasSuffix("/login") }, "no sign-in: \(sent)")

        // Independently of the check's own comparison: the book reads back exactly as before.
        let after = try await client.snapshot(bookID: plan.bookID, titleHints: [plan.title], includeForm: true)
        let afterRow = try #require(try await client.book(id: plan.bookID, titleHints: [plan.title]))
        #expect(MetadataComparison.differences(expected: before.metadata, observed: after.metadata).isEmpty)
        #expect(before.form?.value(of: "series_index") == after.form?.value(of: "series_index"),
                "series number in the form: \(before.form?.value(of: "series_index") ?? "-") → \(after.form?.value(of: "series_index") ?? "-")")
        #expect(beforeRow.seriesIndex == afterRow.seriesIndex, "listing series_index: \(String(describing: beforeRow.seriesIndex)) → \(String(describing: afterRow.seriesIndex))")
        #expect(beforeRow.series == afterRow.series && beforeRow.isRead == afterRow.isRead && beforeRow.isArchived == afterRow.isArchived)
        let stable = { (form: BookEditForm?) in (form?.fields ?? []).filter { $0.name != "csrf_token" } }
        #expect(stable(before.form) == stable(after.form), "the whole edit form is as before")
    }

    /// What CWA does with a series number on a book that has no series: it keeps the number
    /// (the edit form shows it; `/ajax/listbooks` still returns it, though the client's listing
    /// row drops a number without a series) and stores exactly what it is sent back. Observed
    /// directly, step by step, without the check; `snapshot.py` compares the raw listing value.
    @Test func aBookWithoutASeriesKeepsAChangedNumberAndTakesTheOriginalBack() async throws {
        let (client, _) = try SelfCheckContract.client()
        defer { SelfCheckContract.saveCookies() }
        _ = try await client.serverVersion() // as the app does on connecting: edits depend on the product
        let id = try #require(try await client.listBooks(offset: 0, limit: 100, search: "Persuasion").books.first { $0.title == "Persuasion" }?.id)
        let original = try await client.snapshot(bookID: id, titleHints: ["Persuasion"], includeForm: true)
        let originalText = try #require(original.form?.value(of: "series_index"))
        let originalRow = try #require(try await client.book(id: id, titleHints: ["Persuasion"]))
        #expect(originalRow.series == nil || originalRow.series == "", "Persuasion has no series in the seed")

        var failure: (any Error)?
        do {
            _ = try await client.editField(.seriesIndex, bookID: id, value: "2", recomputeSort: true)
            let changed = try await client.snapshot(bookID: id, titleHints: ["Persuasion"], includeForm: true)
            #expect(Double(changed.form?.value(of: "series_index") ?? "") == 2, "kept without a series: \(changed.form?.value(of: "series_index") ?? "-")")
            print("series_index form text: original “\(originalText)”, changed “\(changed.form?.value(of: "series_index") ?? "-")”")
        } catch {
            failure = error
        }
        _ = try await client.editField(.seriesIndex, bookID: id, value: originalText, recomputeSort: true)
        let restored = try await client.snapshot(bookID: id, titleHints: ["Persuasion"], includeForm: true)
        let restoredRow = try #require(try await client.book(id: id, titleHints: ["Persuasion"]))
        #expect(restored.form?.value(of: "series_index") == originalText)
        #expect(restoredRow.seriesIndex == originalRow.seriesIndex && restoredRow.series == originalRow.series)
        #expect(MetadataComparison.differences(expected: original.metadata, observed: restored.metadata).isEmpty)
        if let failure { throw failure }
    }
}

/// The read/archive value-route fallback (`BookEditor.set` when `capabilities.toggleRoutes ==
/// false`), driven against the real routes. Nothing about the server is changed or pretended: the
/// client is told the toggle routes are missing, so it uses `/ajax/editbooks/read_status` and
/// `is_archived` (which 4.0.8 has, with its toggle bug). Metamorphosis, as in the CWAClient toggle
/// test, which already creates the editor's read record for it; restored to its starting state.
@Suite(
    "Read/archive value-route fallback (live local test server)",
    .serialized,
    .enabled(if: SelfCheckContract.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct ValueRouteFallbackContractTests {
    @Test func everyChangeLandsThroughTheValueRoutes() async throws {
        let (client, log) = try SelfCheckContract.client()
        defer { SelfCheckContract.saveCookies() }
        _ = try await client.serverVersion() // as the app does on connecting: edits depend on the product
        let previous = client.capabilities
        client.capabilities = ServerCapabilities(serverVersion: previous.serverVersion, toggleRoutes: false)
        defer { client.capabilities = previous }

        let hints = ["Metamorphosis"]
        let id = try #require(try await client.listBooks(offset: 0, limit: 100, search: "Metamorphosis").books.first { $0.title == "Metamorphosis" }?.id)
        let original = try #require(try await client.book(id: id, titleHints: hints))
        let editor = BookEditor(remote: client, store: try LibraryStore.inMemory())
        let start = log.all.count

        var failure: (any Error)?
        do {
            for flag in [BookFlag.read, .archived] {
                for from in [false, true] {
                    for to in [false, true] {
                        try await editor.set(flag, to: from, bookID: id, titleHints: hints)
                        let change = try await editor.set(flag, to: to, bookID: id, titleHints: hints)
                        let now = try #require(try await client.book(id: id, titleHints: hints))
                        #expect(now.value(of: flag) == to, "\(flag) \(from) → \(to)")
                        #expect(change == (from == to ? .alreadySet : .changed))
                    }
                }
            }
        } catch {
            failure = error
        }
        try await editor.set(.read, to: original.isRead, bookID: id, titleHints: hints)
        try await editor.set(.archived, to: original.isArchived, bookID: id, titleHints: hints)
        let restored = try #require(try await client.book(id: id, titleHints: hints))
        #expect(restored.isRead == original.isRead && restored.isArchived == original.isArchived)

        let writes = Set(log.all.dropFirst(start).filter { !$0.hasPrefix("GET") })
        let expected: Set = client.usesJSONAPI ? ["POST /api/v1/books/\(id)/read", "POST /api/v1/books/\(id)/archive"]
            : ["POST /ajax/editbooks/read_status", "POST /ajax/editbooks/is_archived"]
        #expect(writes == expected,
                "only the value routes, never the toggle routes: \(writes)")
        if let failure { throw failure }
    }
}

/// Settings and the editor's client, sharing the CWAClient contract suite's session files.
enum SelfCheckContract {
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    /// `CWA_CONTRACT_CACHE_DIR` gives a version-matrix run its own sessions (test-server/matrix.sh).
    static let cacheDirectory = ProcessInfo.processInfo.environment["CWA_CONTRACT_CACHE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        ?? repoRoot.appendingPathComponent(".cache")
    static let cookieFile = cacheDirectory.appendingPathComponent("contract-cookies.plist")
    static let attemptsFile = cacheDirectory.appendingPathComponent("contract-login-attempts.json")

    static let settings: (url: String, credentials: Credentials)? = {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["CWA_CONTRACT_URL"], let user = env["CWA_CONTRACT_USER"],
              let password = env["CWA_CONTRACT_PASSWORD"], !url.isEmpty,
              let host = URL(string: url)?.host, ["127.0.0.1", "localhost"].contains(host)
        else { return nil }
        return (url, Credentials(username: user, password: password))
    }()

    /// Stock Calibre-Web has no `/health`: it answers 404 (docs/API_NOTES.md §17).
    private static let isCalibreWeb = ProcessInfo.processInfo.environment["CWA_CONTRACT_VERSION"]?.hasPrefix("Calibre-Web/") == true

    static let isAvailable: Bool = {
        guard let settings, let url = URL(string: settings.url + "/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        let ok = Flag()
        let semaphore = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, _ in
            // 503 with CWA's status JSON is a "degraded" CWA: 3.1.4 always answers so (docs/COMPATIBILITY.md).
            let status = (response as? HTTPURLResponse)?.statusCode
            ok.value = status == 200 || (status == 404 && isCalibreWeb) || (status == 503 && data.map { String(decoding: $0, as: UTF8.self).contains("\"version\"") } == true)
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 5)
        return ok.value
    }()

    private final class Flag: @unchecked Sendable { var value = false }

    nonisolated(unsafe) private static var storage: HTTPCookieStorage?
    nonisolated(unsafe) private static var cached: (CWAClient, RequestLog)?
    private static let lock = NSLock()

    static func client() throws -> (CWAClient, RequestLog) {
        try lock.withLock {
            if let cached { return cached }
            guard let settings else { throw CocoaError(.featureUnsupported) }
            let storage = URLSessionConfiguration.ephemeral.httpCookieStorage ?? HTTPCookieStorage.shared
            if let data = try? Data(contentsOf: cookieFile),
               let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] {
                for entry in list {
                    let properties = Dictionary(uniqueKeysWithValues: entry.map { (HTTPCookiePropertyKey($0.key), $0.value) })
                    if let cookie = HTTPCookie(properties: properties) { storage.setCookie(cookie) }
                }
            }
            let log = RequestLog()
            let client = CWAClient(session: CWASession(
                configuration: try ServerConfiguration(serverURL: settings.url, userAgent: "Colophon-ContractTests/1"),
                transport: RecordingTransport(inner: URLSessionTransport(cookieStorage: storage), log: log),
                credentialProvider: StaticCredentialProvider(settings.credentials),
                rateLimiter: LoginRateLimiter(store: FileLoginAttemptStore(url: attemptsFile))
            ))
            self.storage = storage
            cached = (client, log)
            return (client, log)
        }
    }

    static func saveCookies() {
        lock.withLock {
            guard let cookies = storage?.cookies else { return }
            let properties = cookies.compactMap { cookie -> [String: Any]? in
                cookie.properties.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) }
            }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: properties, format: .binary, options: 0) else { return }
            try? data.write(to: cookieFile, options: .atomic)
        }
    }
}

final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func append(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

/// The real transport, recording each request's method and path.
struct RecordingTransport: HTTPTransport {
    let inner: any HTTPTransport
    let log: RequestLog

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        log.append("\(request.httpMethod ?? "GET") \(request.url?.path(percentEncoded: true) ?? "?")")
        return try await inner.send(request)
    }

    func clearCookies() async { await inner.clearCookies() }
    func clearCookies(forHost host: String) async { await inner.clearCookies(forHost: host) }
    func addCookies(_ cookies: [HTTPCookie]) async { await inner.addCookies(cookies) }
    func cookies(forHost host: String) async -> [HTTPCookie] { await inner.cookies(forHost: host) }
}
