import Foundation
import Testing
@testable import CWAClient

/// Where Calibre-Web's own answers differ from CWA 4's (docs/API_NOTES.md §17).
@Suite("Calibre-Web")
struct CalibreWebTests {
    /// The head and navigation every page of 0.6.28 has, cut to what the client reads.
    static func page(_ body: String, theme: String = "standard", admin: Bool = false) -> String {
        """
        <!DOCTYPE html><html lang="en"><head><title>My Books | Page</title>
        <link href="/static/css/libs/bootstrap5.min.css" rel="stylesheet"><link href="/static/css/\(theme).css" rel="stylesheet"></head>
        <body><a class="navbar-brand" href="/">My Books</a><a id="top_user" href="/me"><span>editor</span></a>
        \(admin ? #"<a id="top_admin" href="/admin/view">Admin</a>"# : "")<input name="csrf_token" value="t">\(body)</body></html>
        """
    }

    static let about = page("""
    <table id="stats"><tr><th>35</th><td>Books in this Library</td></tr></table>
    <table id="libs"><thead><tr><th>Program</th><th>Installed Version</th></tr></thead>
    <tr><th>Calibre Web</th><td>0.6.28 - 0123abc - 2026-11-01T10:00:00+00:00</td></tr><tr><th>Python</th><td>3.12.3</td></tr></table>
    """, admin: true)

    static func client(admin: Bool) throws -> (CWAClient, StubTransport) {
        let transport = StubTransport { request in
            let url = request.url!
            switch url.path {
            case "/login": return .html(page(#"<form method="POST"><input name="username"><input name="password"></form>"#), url: url)
            case "/me": return .html(page("", admin: admin), url: url)
            case "/stats" where admin: return .html(about, url: url)
            case "/ajax/editbooks/title", "/ajax/editbooks/authors", "/ajax/editbooks/is_archived":
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"],
                                    body: Data(#"{"success": true, "newValue": "New"}"#.utf8), url: url)
            default: return .html("<title>404</title>", status: 404, url: url)
            }
        }
        let configuration = try ServerConfiguration(serverURL: "http://cwa.test")
        return (CWAClient(session: CWASession(configuration: configuration, transport: transport, credentialProvider: nil)), transport)
    }

    // MARK: Recognising it

    @Test func bothThemesAreRecognisedAndOtherServersAreNot() throws {
        #expect(CalibreWebDetection.isPage(Self.page("")))
        #expect(CalibreWebDetection.isPage(Self.page("", theme: "caliBlur")))
        #expect(!CalibreWebDetection.isPage(#"<link href="/static/css/libs/bootstrap.min.css"><link href="/static/css/caliBlur.css"><a class="navbar-brand">"#),
                "CWA, NextGen and older Calibre-Web")
        #expect(!CalibreWebDetection.isPage(#"<link href="/css/libs/bootstrap5.min.css">"#), "any other Bootstrap 5 site")
    }

    @Test func theVersionIsReadForAnAdministratorOnly() async throws {
        let (admin, _) = try Self.client(admin: true)
        let known = try await admin.serverInfo().version
        #expect(known.displayName == "Calibre-Web 0.6.28")
        #expect(known.isTested)
        let (editor, _) = try Self.client(admin: false)
        let unknown = try await editor.serverInfo().version
        #expect(unknown == .calibreWebWithoutNumber)
        #expect(unknown.displayName == "Calibre-Web")
        #expect(unknown.compatibility == .untested, "read-only until the check has passed")
    }

    @Test func anAddressProbeFindsIt() async throws {
        let (client, transport) = try Self.client(admin: false)
        let result = await AddressProbe.run(client.configuration, transport: transport)
        #expect(result.isUsable)
        #expect(result.version == .calibreWebWithoutNumber)
    }

    @Test func aHiddenVersionAgreesWithAKnownOne() throws {
        let known = try #require(ServerVersion("Calibre-Web/0.6.28"))
        let newer = try #require(ServerVersion("Calibre-Web/0.6.29"))
        #expect(known.agrees(with: .calibreWebWithoutNumber) && ServerVersion.calibreWebWithoutNumber.agrees(with: known))
        #expect(!known.agrees(with: newer) && !ServerVersion.tested.agrees(with: .calibreWebWithoutNumber))
        for version in [known, newer, .calibreWebWithoutNumber] {
            #expect(ServerVersion(version.storageKey) == version, "\(version.storageKey)")
        }
        #expect(WriteAccessGrant(version: "Calibre-Web").covers(.calibreWebWithoutNumber))
        #expect(!WriteAccessGrant(version: "Calibre-Web").covers(newer))
        #expect(!KoboToken.tokenPageIsReadOnly(on: known))
    }

    // MARK: Edits

    @Test func editsAreSentAsJSONWithAListOfBooks() async throws {
        let (client, transport) = try Self.client(admin: false)
        _ = try await client.serverVersion()
        _ = try await client.editField(.title, bookID: 12, value: "New", recomputeSort: false)
        let request = try #require(transport.requests.last { $0.url?.path == "/ajax/editbooks/title" })
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true)
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(body["pk"] as? [Int] == [12], "a list: the server walks over it")
        #expect(body["value"] as? String == "New")
        #expect(body["checkT"] as? Bool == false)
    }

    @Test func otherServersStillGetAForm() {
        let request = CWAClient.editFieldRequest(.authors, bookID: 3, value: "A")
        #expect(request.body == .form([FormField("pk", "3"), FormField("value", "A"), FormField("checkA", "true")]))
    }

    @Test func anUnidentifiedServerIsToldApartByItsRefusal() async throws {
        let transport = StubTransport { request in
            let json = request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true
            guard request.url?.path == "/ajax/editbooks/title" else { return .html(Self.page(""), url: request.url!) }
            return json ? HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"],
                                       body: Data(#"{"success": true, "newValue": "New"}"#.utf8), url: request.url!)
                : .html("<title>415</title>", status: 415, url: request.url!)
        }
        let client = CWAClient(session: CWASession(configuration: try ServerConfiguration(serverURL: "http://cwa.test"),
                                                   transport: transport, credentialProvider: nil))
        _ = try await client.editField(.title, bookID: 1, value: "New")
        _ = try await client.editField(.title, bookID: 2, value: "New")
        let sent = transport.requests.filter { $0.url?.path == "/ajax/editbooks/title" }.map { $0.value(forHTTPHeaderField: "Content-Type") ?? "" }
        #expect(sent.count == 3 && sent.dropFirst().allSatisfy { $0.hasPrefix("application/json") }, "asked once, then remembered: \(sent)")
    }

    // MARK: Reading

    @Test func datesAddedKeepTheServersOrder() async throws {
        func row(_ id: Int, _ modified: String) -> String {
            #"{"id": \#(id), "uuid": "u\#(id)", "title": "B\#(id)", "atom_timestamp": "\#(modified)"}"#
        }
        // 4 was edited today; 3 was not edited; 2 was edited later than 3 was added; 1 was not.
        let rows = [row(4, "2026-12-30T12:00:00+00:00"), row(3, "2026-03-03T00:00:00+00:00"),
                    row(2, "2026-12-29T00:00:00+00:00"), row(1, "2026-01-01T00:00:00+00:00")].joined(separator: ",")
        let transport = StubTransport { request in
            let url = request.url!
            switch url.path {
            case "/login": return .html(Self.page(""), url: url)
            case "/ajax/listbooks":
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"],
                                    body: Data(#"{"total": 4, "totalNotFiltered": 4, "rows": [\#(rows)]}"#.utf8), url: url)
            case "/ajax/book/u4":
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"],
                                    body: Data(#"{"application_id": 4, "uuid": "u4", "timestamp": "2026-04-04 00:00:00.5+00:00"}"#.utf8), url: url)
            default: return .html("<title>404</title>", status: 404, url: url)
            }
        }
        let client = CWAClient(session: CWASession(configuration: try ServerConfiguration(serverURL: "http://cwa.test"), transport: transport,
                                                   credentialProvider: StaticCredentialProvider(Credentials(username: "a", password: "b"))))
        _ = try await client.serverVersion()
        let days = try await client.listBooks(offset: 0).books.map { $0.dateAdded.formatted(.iso8601.year().month().day()) }
        #expect(days == ["2026-04-04", "2026-03-03", "2026-03-03", "2026-01-01"])
    }

    @Test func aRefusedSendMayComeWithoutAList() throws {
        let answer = try EReaderSendParser().parseSendResponse(Data(#"{"type": "danger", "message": "Please configure the SMTP mail settings first..."}"#.utf8))
        #expect(answer == .refused("Please configure the SMTP mail settings first..."))
    }

    @Test func theOtherThemeMarksAPublicShelfWithAGlobe() throws {
        let shelves = try ShelfPageParser.sidebarShelves("""
        <a href="/shelf/1" title="Krimis (4)"><i class="bi bi-globe shelf"></i> Krimis <span class="badge">4</span></a>
        <a href="/shelf/2" title="Meine (1)"><i class="bi bi-lock shelf"></i> Meine</a>
        """)
        #expect(shelves.map(\.name) == ["Krimis", "Meine"])
        #expect(shelves.map(\.isPublic) == [true, false])
    }

    @Test func theTranslatedPublicSuffixIsNotPartOfTheName() throws {
        let shelves = try ShelfPageParser.sidebarShelves("""
        <li><a href="/shelf/1"><i class="bi"></i> Krimis (öffentlich) <span class="badge">4</span></a></li>
        <li><a href="/shelf/2"><i class="bi"></i> Dune (Reihe) <span class="badge">6</span></a></li>
        """)
        #expect(shelves.map(\.name) == ["Krimis", "Dune (Reihe)"])
        #expect(shelves.map(\.isPublic) == [true, false])
    }

    @Test func detailsWithUnescapedTextAreRead() throws {
        let json = """
        {
          "pubdate": "1897-05-26 00:00:00",
          "title": "The "Best", of: \\ Bram",
          "format_metadata": {
          
            "EPUB": {
              "mtime": "2026-12-30 16:10:11.125915",
              "size": 1454,
              "path": ""
            }
            
          },
          "formats": [
          
            "EPUB"
          
          ],
          "series": null,
          "cover": "/opds/cover/35",
          "languages": [
          
            "eng"
          
          ],
          "comments": "<p class=\\"x\\">One
          "tags": [ two</p>
        ",
          "tags": [
          
            "Say "Hello"",
          
            "Essays"
          
          ],
          "application_id": 35,
          "series_index": "2.0",
          "last_modified": "2026-12-30 16:10:11.125915",
          "author_sort": "Stoker, "Bram"",
          "uuid": "f8d4",
          "timestamp": "2026-12-30 16:00:09.293978",
          "thumbnail": "/opds/cover/35",
          "main_format": {
            "epub": "/opds/download/35/epub/"
          },
          "rating": "9.0",
          "authors": [
          
            "Bram "The Man" Stoker"
          
          ],
          "other_formats": {
           },
          "title_sort": "Best"
        }
        """
        let details = try #require(try BookDetailsParser().parse(Data(json.utf8)))
        #expect(details.id == 35 && details.uuid == "f8d4" && details.rating == 9)
        #expect(details.tags == ["Say \"Hello\"", "Essays"])
        #expect(details.authors == ["Bram \"The Man\" Stoker"])
        #expect(details.formats.map(\.size) == [1454])
        #expect(details.pubdate != nil && details.lastModified != nil)
        #expect(throws: CWAError.self) { try BookDetailsParser().parse(Data("<html>".utf8)) }
    }

    @Test func aBookPageGivesFormatsTagsAndRating() throws {
        let html = Self.page("""
        <div class="single"><div class="cover"><img id="detailcover" src="/cover/18/og"></div>
        <a href="/download/18/epub/18.epub" id="btnGroupDrop1epub"><span></span>EPUB (602.9 kB)</a>
        <a href="/download/18/pdf/18.pdf">PDF (1.0 MB)</a><p class="author"><a href="/author/stored/10">Bram Stoker</a></p>
        <div class="rating"><span class="bi bi-star-fill"></span><span class="bi bi-star-fill"></span><span class="bi bi-star"></span></div>
        <div class="tags"><a href="/category/stored/1">Classics</a> <a href="/category/stored/2">Horror</a></div></div>
        """)
        let details = try #require(try BookPageParser.details(html, bookID: 18))
        #expect(details.formats.map(\.format) == ["EPUB", "PDF"])
        #expect(details.formats.first?.size == 602_900)
        #expect(details.rating == 4 && details.tags == ["Classics", "Horror"] && details.authors == ["Bram Stoker"])
        #expect(try BookPageParser.details(Self.page("nothing"), bookID: 18) == nil)
    }

    @Test func sidebarShelvesDropTheCountBadge() throws {
        let shelves = try ShelfPageParser.sidebarShelves(Self.page("""
        <li><a href="/shelf/1"><i class="bi"></i> Detective Fiction (Public) <span class="badge rounded-pill">6</span></a></li>
        <li><a href="/shelf/4"><i class="bi"></i> Top (10) <span class="badge rounded-pill">3</span></a></li><li id="nav_createshelf"></li>
        """))
        #expect(shelves.map(\.name) == ["Detective Fiction", "Top (10)"])
        #expect(shelves.map(\.isPublic) == [true, false])
    }
}
