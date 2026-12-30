import Foundation
import Testing
@testable import CWAClient

/// Where Calibre-Web-NextGen's answers differ from CWA 4's (docs/API_NOTES.md §16).
@Suite("Calibre-Web-NextGen")
struct NextGenTests {
    static func row(_ id: Int, archived: Bool = false) -> String {
        #"{"id": \#(id), "uuid": "u\#(id)", "title": "T\#(id)", "atom_timestamp": "2026-12-30T12:00:00+00:00", "is_archived": \#(archived), "internal_identifiers": ""}"#
    }

    static func date(_ id: Int) -> String { "2026-01-\(id < 10 ? "0" : "")\(id)T00:00:00+00:00" }

    /// A listing of books 6…1 (newest first) where 5 and 2 are archived, served as NextGen does.
    static func client(api: Bool = true) throws -> (CWAClient, StubTransport) {
        let archived: Set = [5, 2]
        let transport = StubTransport { request in
            let url = request.url!
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func number(_ name: String) -> Int { items.first { $0.name == name }?.value.flatMap(Int.init) ?? 0 }
            func item(_ id: Int) -> String { #"{"id": \#(id), "date_added": "\#(date(id))"}"# }
            func json(_ text: String) -> HTTPResponse {
                HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data(text.utf8), url: url)
            }
            let all = Array((1...6).reversed())
            switch url.path {
            case "/ajax/listbooks":
                let rows = all.dropFirst(number("offset")).prefix(number("limit")).map { row($0, archived: archived.contains($0)) }
                return json(#"{"total": 6, "totalNotFiltered": 6, "rows": [\#(rows.joined(separator: ","))]}"#)
            case "/api/v1/books" where api:
                let wantsArchived = items.contains { $0.name == "filter" && $0.value == "archived" }
                let shown = all.filter { archived.contains($0) == wantsArchived }
                    .dropFirst((number("page") - 1) * number("per_page")).prefix(number("per_page"))
                return json(#"{"items": [\#(shown.map(item).joined(separator: ","))]}"#)
            case let path where api && path.hasPrefix("/api/v1/books/"):
                return json(item(Int(url.lastPathComponent)!))
            default:
                return .html("<title>404</title>", status: 404, url: url)
            }
        }
        let configuration = try ServerConfiguration(serverURL: "http://cwa.test")
        return (CWAClient(session: CWASession(configuration: configuration, transport: transport, credentialProvider: nil)), transport)
    }

    @Test(arguments: [(0, 6), (0, 2), (2, 2), (4, 2), (3, 2), (1, 4)])
    func theListingGetsTheRealDateAdded(offset: Int, limit: Int) async throws {
        let (client, _) = try Self.client()
        let page = try await client.listBooks(offset: offset, limit: limit)
        #expect(page.books.map(\.id) == Array((1...6).reversed().dropFirst(offset).prefix(limit)))
        for book in page.books {
            #expect(book.dateAdded == CWADateParser.parse(Self.date(book.id)), "book \(book.id)")
        }
    }

    @Test func oneBookFoundBySearchGetsItsDateToo() async throws {
        let (client, transport) = try Self.client()
        let book = try #require(try await client.book(id: 6, titleHints: ["T6"]))
        #expect(book.dateAdded == CWADateParser.parse(Self.date(6)))
        #expect(transport.requests.allSatisfy { !($0.url?.query ?? "").contains("search=") || $0.url?.path == "/ajax/listbooks" },
                "an API search would be recorded in the account's search history")
    }

    @Test func withoutTheAPIThePageIsKept() async throws {
        let (client, _) = try Self.client(api: false)
        let page = try await client.listBooks(offset: 0, limit: 6)
        #expect(page.books.count == 6)
    }

    @Test func aCWAListingAsksNothingMore() async throws {
        let transport = StubTransport { request in
            HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data("""
            {"total": 1, "rows": [{"id": 1, "uuid": "u", "title": "T", "atom_timestamp": "2026-12-09T01:51:12+00:00"}]}
            """.utf8), url: request.url!)
        }
        let client = CWAClient(session: CWASession(configuration: try ServerConfiguration(serverURL: "http://cwa.test"),
                                                   transport: transport, credentialProvider: nil))
        _ = try await client.listBooks(offset: 0, limit: 5)
        #expect(transport.requests.count == 1)
    }

    @Test func textColumnsKeepTheirNameAndKind() throws {
        let form = try EditFormParser().parse("""
        <form id="book_edit_frm">
        <label for="custom_column_3"> Genre (Komma getrennt) </label>
        <textarea name="custom_column_3" id="custom_column_3" data-custom-column-text>Horror,\nEpistolary</textarea>
        <label for="custom_column_4">Shelf (old)</label>
        <input type="text" name="custom_column_4" id="custom_column_4" value="A" data-custom-column-text>
        <label for="custom_column_5">Topic (x)</label>
        <div class="input-group"><textarea name="custom_column_5" id="custom_column_5" data-custom-column-text></textarea>
        <span><button data-column-id="5" data-column-name="Topic (x)"></button></span></div>
        <label for="custom_column_6">Notes (mine)</label><textarea name="custom_column_6" id="custom_column_6"></textarea>
        </form>
        """, bookID: 1)
        #expect(form.customColumns.map(\.label) == ["Genre", "Shelf (old)", "Topic (x)", "Notes (mine)"])
        #expect(form.customColumns.map(\.kind) == [.text, .text, .text, .comments])
        #expect(CustomColumnRules.items(form.value(of: "custom_column_3") ?? "") == ["Horror", "Epistolary"])
    }

    @Test func aButtonThatSendsAtOnceIsAnOption() throws {
        let page = try EReaderSendParser().parseBookPage("""
        <button id="sendToEReaderBtn" data-direct-send="true" data-book-id="2" data-book-format="Epub" data-convert="0"
        data-selected-emails="a@example.invalid, b@example.invalid" title="Send to eReader"></button>
        """, bookID: 2)
        #expect(page.options == [EReaderSendOption(format: "epub", convert: 0, label: "Send to eReader")])
        #expect(page.addresses == ["a@example.invalid", "b@example.invalid"])
    }

    @Test func fieldsTheAppDoesNotKnowGoBackWithTheShelfForm() throws {
        var settings = try ShelfFormParser().parse("""
        <form><input type="hidden" name="csrf_token" value="x"><input name="title" value="S">
        <input type="hidden" name="_visibility_present" value="1"><input type="checkbox" name="is_public" checked>
        <input type="checkbox" name="opds_expose" checked><button type="submit" id="submit">Save</button></form>
        """)
        settings.isPublic = false
        let request = CWAClient.shelfFormRequest(path: "/shelf/edit/1", settings: settings)
        guard case .form(let fields) = request.body else { Issue.record("not a form"); return }
        #expect(fields == [FormField("title", "S"), FormField("_visibility_present", "1"), FormField("opds_expose", "on")])
    }

    @Test func aHeaderSignInRefusedByTheFeedsUsesThePages() async throws {
        let transport = StubTransport { request in
            request.url?.path.hasPrefix("/opds") == true
                ? HTTPResponse(statusCode: 401, headers: ["Content-Type": "application/atom+xml"], body: Data(), url: request.url!)
                : .html("<html></html>", url: request.url!)
        }
        let configuration = try ServerConfiguration(serverURL: "http://cwa.test", customHeaders: [CustomHeader(name: "Remote-User", value: "a")])
        let client = CWAClient(session: CWASession(configuration: configuration, transport: transport,
                                                   credentialProvider: nil, basicPolicy: .headers))
        #expect(client.supportsFeeds)
        await #expect(throws: CWAError.self) { _ = try await client.opdsBooks(offset: 0) }
        #expect(!client.supportsFeeds && !client.supportsDetailsRoute)
        #expect(try await client.probeRead(HTTPRequest(path: "/opds", auth: .basic, expects: .xml)) == .absent)
    }
}
