import Foundation
import Testing
@testable import CWAClient

/// A small imitation of CWA 5's `/api/v1` (docs/API_NOTES.md §18), in the shapes a 5.0.0 server
/// answered on 2026-12-30.
final class FakeAPIServer: @unchecked Sendable {
    struct Book {
        var id: Int
        var title: String
        var sort: String
        var added: String
        var modified = "2026-12-01T10:00:00"
        var tags: [String] = []
        var read = false
        var archived = false
        var mood: String?
    }

    private let lock = NSLock()
    private var _books: [Book]
    private var _signedIn = false
    private var _logins = 0
    var isEditor = true
    /// With anonymous browsing on, a signed-out request is answered as the guest.
    var allowsGuests = false
    var version = "CWA/v5.0.0"

    init(_ books: [Book]) { _books = books }

    var books: [Book] {
        get { lock.withLock { _books } }
        set { lock.withLock { _books = newValue } }
    }
    var logins: Int { lock.withLock { _logins } }
    func expireSession() { lock.withLock { _signedIn = false } }

    lazy var transport = StubTransport { self.respond($0) } // keeps the server alive with its client

    func client(capabilities: ServerCapabilities = .unknown, password: String = "secret") throws -> CWAClient {
        let client = CWAClient(session: CWASession(
            configuration: try ServerConfiguration(serverURL: "http://cwa.test"), transport: transport,
            credentialProvider: StaticCredentialProvider(Credentials(username: "editor", password: password)),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10))
        ))
        client.capabilities = capabilities
        return client
    }

    /// The bodies sent with one method and path, as JSON objects.
    func sent(_ method: String, _ path: String) -> [[String: Any]] {
        transport.requests.filter { $0.httpMethod == method && $0.url?.path == path }.map {
            ((try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data())) as? [String: Any]) ?? [:]
        }
    }

    private func item(_ book: Book) -> [String: Any] {
        ["id": book.id, "title": book.title, "date_added": book.added, "last_modified": book.modified,
         "read": book.read, "archived": book.archived, "formats": ["EPUB"]]
    }

    private func detail(_ book: Book) -> [String: Any] {
        var detail = item(book)
        detail["title_sort"] = book.sort
        detail["author_sort"] = "Sort, Author"
        detail["authors"] = [["id": 1, "name": "Author Sort"]]
        detail["series"] = NSNull()
        detail["series_index"] = 1.0
        detail["tags"] = book.tags.enumerated().map { ["id": $0.offset, "name": $0.element] as [String: Any] }
        detail["publishers"] = [Any]()
        detail["languages"] = [["id": "eng", "name": "English"]]
        detail["rating"] = 7
        detail["pubdate"] = "1925-04-10"
        detail["description_html"] = "<p>Text</p>"
        detail["identifiers"] = [["type": "isbn", "val": "123"]]
        detail["formats"] = [["format": "EPUB", "size_bytes": 1454]]
        detail["cover_url"] = "/cover/\(book.id)"
        if isEditor {
            detail["editable_columns"] = [["key": "custom_column_1", "label": "Mood", "datatype": "enumeration", "is_multiple": false,
                                           "enum_values": ["Happy", "Sad"], "value": book.mood ?? NSNull()] as [String: Any]]
        }
        return detail
    }

    private func row(_ book: Book) -> [String: Any] {
        ["id": book.id, "title": book.title, "sort": book.sort, "author_sort": "Sort, Author", "authors": ["Author Sort"], "series": "",
         "series_index": 1.0, "tags": book.tags, "publishers": "", "languages": ["eng"], "comments": "<p class=\"raw\">Text</p>",
         "rating": 7, "cover_url": "/cover/\(book.id)", "custom_column_1": book.mood ?? NSNull()]
    }

    private func respond(_ request: URLRequest) -> HTTPResponse {
        lock.withLock {
            let url = request.url!
            let method = request.httpMethod ?? "GET"
            let body = ((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]) ?? [:]
            func json(_ object: [String: Any], _ status: Int = 200) -> HTTPResponse {
                .json(try! JSONSerialization.data(withJSONObject: object), status: status, url: url)
            }
            func problem(_ status: Int, _ message: String) -> HTTPResponse { json(["error": ["code": "x", "message": message]], status) }
            func list(_ items: [[String: Any]], _ more: [String: Any] = [:]) -> HTTPResponse {
                json(["items": items, "total": items.count, "page": 1, "pages": 1].merging(more) { $1 })
            }
            switch url.path {
            case "/health": return json(["status": "ok", "version": version])
            case "/login": return .html("<!doctype html><title>Calibre-Web Automated</title><div id=\"svelte\"></div>", url: url)
            case "/api/v1/auth/csrf": return json(["csrf_token": "token"])
            case "/api/v1/auth/login":
                _logins += 1
                guard body["password"] as? String == "secret" else { return problem(401, "Wrong Username or Password") }
                _signedIn = true
                return json(["id": 2, "name": "editor"])
            case let path where !path.hasPrefix("/api/v1/"): return .html("<title>Error 404</title>", status: 404, url: url)
            default: break
            }
            if !_signedIn {
                guard allowsGuests, method == "GET" else { return problem(401, "Login required") }
                if url.path == "/api/v1/auth/me" { return json(["name": "Guest", "anonymous": true, "role": [String: Any]()]) }
            }
            if method != "GET", request.value(forHTTPHeaderField: "X-CSRFToken") != "token" {
                return .html("<title>400</title><p>The CSRF token is missing.</p>", status: 400, url: url)
            }
            let parts = url.path.split(separator: "/").map(String.init)
            let index = parts.count > 3 ? Int(parts[3]).flatMap { id in _books.firstIndex { $0.id == id } } : nil
            switch (method, parts[2]) {
            case ("GET", "auth"):
                if url.path.hasSuffix("/profile") {
                    return json(["profile": ["kindle_mail": ""], "options": ["languages": [["code": "eng", "name": "English"]]]])
                }
                return json(["name": "editor", "locale": "en", "anonymous": false, "role": ["edit": isEditor, "download": true],
                             "features": ["kobo_sync": false]])
            case ("GET", "table"):
                guard isEditor else { return problem(403, "Forbidden") }
                return list(_books.map(row), ["total_unfiltered": _books.count,
                                              "columns": [["key": "title"], ["key": "custom_column_1", "label": "Mood", "datatype": "enumeration"]]])
            case ("GET", "lists"): return list(_books.filter(\.archived).map(item))
            case ("GET", "books"):
                if parts.count == 3 { return list(_books.filter { !$0.archived }.map(item)) }
                return index.map { json(detail(_books[$0])) } ?? problem(404, "Book not found")
            case ("PATCH", "table"), ("PATCH", "books"):
                guard isEditor else { return problem(403, "Forbidden") }
                guard let index else { return problem(404, "Book not found") }
                if let title = body["title"] as? String {
                    _books[index].title = title
                    _books[index].sort = title + " (computed)" // the database does this as it saves, whatever else is sent
                } else if let sort = body["sort"] as? String {
                    _books[index].sort = sort
                }
                if let mood = body["custom_column_1"] as? String {
                    guard ["Happy", "Sad"].contains(mood) else { return problem(400, "custom_column_1: Expected one of: Happy, Sad") }
                    _books[index].mood = mood
                }
                return json(parts[2] == "table" ? row(_books[index]) : detail(_books[index]))
            case ("POST", "shelves"):
                let id = (body["book_ids"] as? [Int])?.first ?? 0
                return json(["results": [["book_id": id, "status": id == 1 ? "added" : id == 2 ? "already_present" : "not_found"]]])
            case ("POST", "duplicates"): return json(["success": true, "preview": [Any]()])
            default: return problem(404, "Not found")
            }
        }
    }
}

@Suite("CWA 5 (JSON API)")
struct JSONAPITests {
    static let gatsby = FakeAPIServer.Book(id: 1, title: "The Great Gatsby", sort: "Great Gatsby, The", added: "2026-03-01T10:00:00.250000+00:00",
                                           tags: ["Classic", "Holmes, Sherlock"], read: true, mood: "Sad")
    static let emma = FakeAPIServer.Book(id: 2, title: "Emma", sort: "Emma", added: "2026-02-01T10:00:00+00:00", archived: true)

    func server() -> FakeAPIServer { FakeAPIServer([Self.gatsby, Self.emma]) }
    static let four = ServerCapabilities(serverVersion: "CWA/v4.0.8")

    // MARK: Signing in

    @Test func signsInThroughTheAPIWhenTheLoginPageHasNoForm() async throws {
        let server = server()
        let client = try server.client()
        try await client.session.login(Credentials(username: "editor", password: "secret"))
        #expect(server.logins == 1)
        #expect(client.usesJSONAPI, "found out from /health")
        #expect(try await client.accountName() == "editor")
    }

    @Test func aWrongPasswordIsSaidPlainly() async throws {
        let client = try server().client(password: "wrong")
        _ = try await client.serverVersion()
        await #expect(throws: CWAError.unauthorized(.invalidCredentials)) { try await client.session.login(Credentials(username: "editor", password: "wrong")) }
    }

    @Test func anEndedSessionIsRenewedOnce() async throws {
        let server = server()
        let client = try server.client()
        _ = try await client.serverVersion()
        _ = try await client.listBooks(offset: 0)
        server.expireSession()
        #expect(try await client.listBooks(offset: 0).books.count == 2)
        #expect(server.logins == 2)
    }

    @Test func theGuestsAnswerCountsAsAnEndedSession() async throws {
        let server = server()
        server.allowsGuests = true
        let client = try server.client()
        _ = try await client.serverVersion()
        #expect(try await client.accountName() == "editor", "signed in instead of taking the guest's answer")
        server.expireSession()
        _ = try await client.listBooks(offset: 0)
        #expect(server.logins == 2, "the guest's library never becomes the account's")
    }

    @Test func aServerUpdatedFromCWA4IsNoticedByTheSync() async throws {
        let server = server()
        let client = try server.client(capabilities: Self.four)
        #expect(!client.usesJSONAPI)
        let page = try await client.listBooks(offset: 0)
        #expect(page.books.map(\.title) == ["The Great Gatsby", "Emma"])
        #expect(client.usesJSONAPI)
    }

    @Test func aMissingListingOnCWA4IsStillAnError() async throws {
        let server = server()
        server.version = "CWA/v4.0.8"
        let client = try server.client(capabilities: Self.four)
        client.session.capabilityBox.version = ServerVersion("CWA/v4.0.8")
        await #expect(throws: CWAError.self) { _ = try await client.listBooks(offset: 0) }
    }

    // MARK: Reading

    @Test func editorsGetTheListingInBulkWithArchivedBooks() async throws {
        let server = server()
        let client = try server.client()
        _ = try await client.serverVersion()
        let page = try await client.listBooks(offset: 0)
        #expect(page.total == 2)
        let gatsby = try #require(page.books.first)
        #expect(gatsby.tags == ["Classic", "Holmes, Sherlock"], "a tag with a comma stays one tag")
        #expect(gatsby.isRead && !gatsby.isArchived && page.books[1].isArchived)
        #expect(gatsby.languages == ["English"])
        #expect(gatsby.comments == "<p class=\"raw\">Text</p>", "as stored, not the cleaned copy")
        #expect(gatsby.customColumns.map(\.value) == ["Sad"])
        #expect(gatsby.dateAdded == Date(timeIntervalSince1970: 1_772_359_200), "whole seconds, like the other servers")
        #expect(!server.transport.paths().contains("/api/v1/books/1"), "no request per book")
        #expect(try await client.book(id: 1, titleHints: []) == gatsby, "the re-read after an edit agrees with the listing")
    }

    @Test func othersGetItBookByBookAndOnlyChangedBooksAgain() async throws {
        let server = server()
        server.isEditor = false
        let client = try server.client()
        _ = try await client.serverVersion()
        let first = try await client.listBooks(offset: 0)
        #expect(first.books.map(\.id) == [1, 2] && first.books[1].isArchived && first.total == 2)
        #expect(first.books[0].tags == ["Classic", "Holmes, Sherlock"])
        server.books[0].read = false // the account's own state does not touch the book
        server.books[1].title = "Emma, again"
        server.books[1].modified = "2026-12-02T10:00:00"
        let second = try await client.listBooks(offset: 0)
        #expect(!second.books[0].isRead && second.books[1].title == "Emma, again")
        let paths = server.transport.paths()
        #expect(paths.count { $0 == "/api/v1/books/1" } == 1 && paths.count { $0 == "/api/v1/books/2" } == 2)
    }

    @Test func aStandInNamesItsBook() {
        let uuid = RemoteBook.placeholderUUID(bookID: 24, dateAdded: "2026-12-30T18:37:14.974119+00:00")
        #expect(RemoteBook.isPlaceholderUUID(uuid) && RemoteBook.bookID(ofPlaceholderUUID: uuid) == 24)
        #expect(RemoteBook.bookID(ofPlaceholderUUID: "b4f91d96-eeda-5aca-9307-3b4b196ced7b") == nil)
    }

    @Test func aStandInIsNotComparedWithARealUUID() {
        let version = ServerVersion("CWA/v5.0.0")!
        let standIn = RemoteBook.placeholderUUID(bookID: 1, dateAdded: "20260301")
        func verdict(_ known: String, _ listed: [String], found: Bool? = nil) -> SameServerCheck.Verdict {
            SameServerCheck.decide(expectedVersion: version, candidateVersion: version, known: [1: known], listed: listed.map { (1, $0) },
                                   knownUUIDsFound: found)
        }
        #expect(verdict("real", [standIn]) == .undecided("No book to compare at this address yet."))
        #expect(verdict("real", [standIn, "real"]) == .same)
        #expect(!verdict("real", [standIn, "other"]).isUsable)
        #expect(verdict(standIn, [standIn, "real"]) == .same)
        #expect(!verdict(standIn, [RemoteBook.placeholderUUID(bookID: 1, dateAdded: "20260302")]).isUsable, "added at another instant")
    }

    // MARK: Writing

    @Test func aTitleEditPutsTheSortTextBackWhenAskedTo() async throws {
        let server = server()
        let client = try server.client()
        _ = try await client.serverVersion()
        _ = try await client.editField(.title, bookID: 1, value: "Gatsby", recomputeSort: false)
        #expect(server.books[0].title == "Gatsby" && server.books[0].sort == "Great Gatsby, The")
        _ = try await client.editField(.title, bookID: 1, value: "Gatsby 2")
        #expect(server.books[0].sort == "Gatsby 2 (computed)")
    }

    @Test func aFullSaveSendsOnlyWhatChanged() async throws {
        let server = server()
        let client = try server.client()
        _ = try await client.serverVersion()
        let snapshot = try await client.snapshot(bookID: 1, titleHints: [], includeForm: true)
        let form = try #require(snapshot.form)
        #expect(!form.rewritesEveryField)
        let nothing = try FullFormProtector.plan(form: form, current: snapshot.metadata, change: FullFormChange()).get()
        #expect(try await client.submitEditForm(nothing.submission).errors.isEmpty)
        #expect(server.sent("PATCH", "/api/v1/books/1").isEmpty)
        let date = FullFormChange(pubdate: .some(PublicationDate(year: 1926, month: 1, day: 2)))
        let plan = try FullFormProtector.plan(form: form, current: snapshot.metadata, change: date).get()
        _ = try await client.submitEditForm(plan.submission)
        let sent = try #require(server.sent("PATCH", "/api/v1/books/1").first)
        #expect(sent.keys.sorted() == ["pubdate"] && sent["pubdate"] as? String == "1926-01-02", "\(sent)")
    }

    @Test func editsGoOneAtATime() async {
        actor Counter {
            var running = 0, most = 0
            func start() { running += 1; most = max(most, running) }
            func end() { running -= 1 }
        }
        let gate = APIWriteGate()
        let counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    await gate.enter()
                    await counter.start()
                    try? await Task.sleep(for: .milliseconds(1))
                    await counter.end()
                    await gate.leave()
                }
            }
        }
        #expect(await counter.most == 1)
    }

    @Test func aRefusedValueComesWithTheServersReason() async throws {
        let client = try server().client()
        _ = try await client.serverVersion()
        await #expect(throws: CWAError.rejected("custom_column_1: Expected one of: Happy, Sad")) {
            _ = try await client.editCustomColumn(key: "custom_column_1", bookID: 1, value: "Ecstatic")
        }
    }

    @Test func anAccountWithoutTheEditRoleIsRefused() async throws {
        let server = server()
        server.isEditor = false
        let client = try server.client()
        _ = try await client.serverVersion()
        await #expect(throws: CWAError.forbidden) { _ = try await client.editField(.title, bookID: 1, value: "X") }
        await #expect(throws: CWAError.forbidden) { _ = try await client.editForm(bookID: 1) }
    }

    @Test func shelfAnswersAreToldApart() async throws {
        let client = try server().client()
        _ = try await client.serverVersion()
        #expect(try await client.addBook(1, toShelf: 5) == .changed)
        #expect(try await client.addBook(2, toShelf: 5) == .alreadyInState)
        await #expect(throws: CWAError.self) { _ = try await client.addBook(3, toShelf: 5) }
    }

    @Test func duplicatesAreOnlyEverPreviewed() async throws {
        let server = server()
        let client = try server.client()
        _ = try await client.serverVersion()
        _ = try? await client.previewDuplicateResolution(.newest)
        let sent = server.sent("POST", "/api/v1/duplicates/resolve")
        #expect(!sent.isEmpty && sent.allSatisfy { $0["dry_run"] as? Bool == true }, "the same route deletes books without it")
    }

    @Test func uploadAnswers() {
        func parse(_ status: Int, _ body: String) -> UploadAnswer {
            UploadAnswer.parse(status: status, body: Data(body.utf8), redirectLocation: nil)
        }
        #expect(parse(202, #"{"status": "queued_for_ingest", "filename": "a.epub"}"#) == .accepted)
        #expect(parse(400, #"{"error": {"code": "invalid_extension", "message": "File extension 'exe' is not allowed"}}"#)
                == .refused("File extension 'exe' is not allowed"))
        guard case .refused = parse(401, #"{"error": {"code": "unauthorized", "message": "Login required"}}"#) else {
            Issue.record("an ended session is refused")
            return
        }
    }

    @Test func noFormatIsAddedToABook() async throws {
        let server = server()
        let client = try server.client()
        _ = try await client.serverVersion()
        #expect(try await client.upload(Data("x".utf8), filename: "a.txt", to: .addFormat(bookID: 1)) == .refused(CWAClient.noFormatUploads))
        #expect(!server.transport.paths(method: "POST").contains("/api/v1/upload"), "it would become a new book")
    }
}
