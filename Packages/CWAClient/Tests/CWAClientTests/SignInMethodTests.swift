import Foundation
import Testing
@testable import CWAClient

@Suite("sign-in without a password: headers and browser sessions")
struct SignInMethodTests {
    let config: ServerConfiguration

    init() throws {
        config = try ServerConfiguration(serverURL: "https://books.example.test",
                                         customHeaders: [CustomHeader(name: "X-Remote-User", value: "editor")])
    }

    func meResponse(_ url: URL) -> HTTPResponse {
        .html(#"<html><body><a id="top_user" href="/me"><span class="glyphicon glyphicon-user"></span> <span class="hidden-sm">editor</span></a><input name="csrf_token" value="t"></body></html>"#, url: url)
    }

    @Test func headerOnlyProfilesAreCheckedOnTheAccountPageAndSendNoBasicCredentials() async throws {
        let transport = StubTransport { request in
            #expect(request.value(forHTTPHeaderField: "X-Remote-User") == "editor", "the header signs every request in")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            switch request.url?.path {
            case "/me": return self.meResponse(request.url!)
            case "/opds/new": return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/atom+xml"],
                                                  body: Data(#"<feed xmlns="http://www.w3.org/2005/Atom"><id>x</id></feed>"#.utf8), url: request.url!)
            default: return .html("<title>404</title>", status: 404, url: request.url!)
            }
        }
        let client = CWAClient(session: CWASession(configuration: config, transport: transport, credentialProvider: nil,
                                                   basicPolicy: .headers))
        #expect(try await client.accountName() == "editor")
        #expect(client.supportsFeeds)
        _ = try await client.opdsBooks(offset: 0)
        #expect(!transport.paths().contains("/login"), "no login form is ever posted")
    }

    @Test func aBrowserSessionUsesItsCookiesAndSkipsBasicRoutes() async throws {
        let transport = StubTransport { request in
            request.url?.path == "/me" ? self.meResponse(request.url!) : .html("<title>404</title>", status: 404, url: request.url!)
        }
        let client = CWAClient(session: CWASession(configuration: config, transport: transport, credentialProvider: nil,
                                                   basicPolicy: .unavailable))
        #expect(!client.supportsFeeds)
        await #expect(throws: CWAError.unauthorized(.noCredentials)) { _ = try await client.opdsBooks(offset: 0) }
        #expect(transport.paths().isEmpty, "a Basic route is not even sent")
        #expect(try await client.accountName() == "editor")
    }

    @Test func anExpiredBrowserSessionAsksForTheUserInsteadOfLoggingIn() async throws {
        // The gateway's cookie expired: it sends the request to its sign-in host.
        let transport = StubTransport { request in
            .redirect(to: "https://sso.example.test/?rd=https%3A%2F%2Fbooks.example.test%2Fme", url: request.url!)
        }
        let client = CWAClient(session: CWASession(configuration: config, transport: transport, credentialProvider: nil,
                                                   basicPolicy: .unavailable))
        await #expect(throws: CWAError.unauthorized(.sessionExpired)) { _ = try await client.accountName() }
        #expect(transport.paths() == ["/me"], "no login attempt without a password")
    }

    @Test func transferredCookiesGoOnEveryKindOfRequest() async throws {
        let storage = HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier: "colophon.tests.\(UUID().uuidString)")
        let transport = URLSessionTransport(cookieStorage: storage)
        let session = CWASession(configuration: config, transport: transport, credentialProvider: nil, basicPolicy: .unavailable)
        let cookies = [
            HTTPCookie(properties: [.domain: "books.example.test", .path: "/", .name: "session", .value: "s"])!,
            HTTPCookie(properties: [.domain: ".example.test", .path: "/", .name: "authelia_session", .value: "g"])!,
        ]
        await session.adoptCookies(cookies)
        let sent = storage.cookies(for: URL(string: "https://books.example.test/cover/1/sm")!) ?? []
        #expect(Set(sent.map(\.name)) == ["session", "authelia_session"], "covers, downloads and uploads use this storage")
        await transport.clearCookies(forHost: "books.example.test")
        #expect(storage.cookies(for: URL(string: "https://books.example.test/")!)?.isEmpty == true)
    }

    @Test func shelvesAreReadFromTheSidebarAndShelfPages() throws {
        let sidebar = """
        <ul><li><a href="/shelf/1"><span class="glyphicon glyphicon-list shelf"></span> Detective Fiction (Public) <span>(6)</span></a></li>
        <li><a href="/shelf/5"><span></span> Kobo Reading <span>(1)</span></a></li>
        <li><a href="/magicshelf/9"><span>📖</span> Currently Reading <span>(0)</span></a></li>
        <li><a href="/shelf/create">Create a shelf</a></li></ul>
        """
        let shelves = try ShelfPageParser.sidebarShelves(sidebar)
        #expect(shelves == [
            RemoteShelf(id: 1, kind: .regular, name: "Detective Fiction", isPublic: true),
            RemoteShelf(id: 5, kind: .regular, name: "Kobo Reading", isPublic: false),
            RemoteShelf(id: 9, kind: .magic, name: "Currently Reading", isPublic: false, icon: "📖"),
        ])
        let page = #"<div class="discover"><a href="/book/6"><img></a><a href="/book/6">Title</a><a href="/book/7">B</a><a href="/book/7/edit">x</a></div>"#
        #expect(try ShelfPageParser.bookIDs(page) == [6, 7])
        #expect(try ShelfPageParser.bookIDs(#"<div class="discover"><h2>Leer</h2></div>"#).isEmpty, "an empty shelf")
        #expect(throws: CWAError.self, "a page without the book grid is not an empty shelf") {
            _ = try ShelfPageParser.bookIDs("<html><body><h1>502 Bad Gateway</h1></body></html>")
        }
    }

    @Test func aBookPageGivesFormatsSizesRatingAndTags() throws {
        // Shaped like CWA v4.0.8's detail.html (test server).
        let html = """
        <a href="/download/6080/epub/6080.epub" class="btn btn-primary action-icon-btn" title="Download EPUB"></a>
        <p class="author"><a href="/author/stored/24">Du Bois, W. E. B.</a></p>
        <div class="rating"><input type="number" name="rating" id="detail-rating" value="3.5" /></div>
        <button type="button" class="meta-pill uuid-copy" data-uuid="13b463e6-57dc-4b5d-8af2-f64cfa5fba8d">Copy UUID</button>
        <div class="formats meta-chip"><span>File sizes</span><span class="meta-value">
          <a href="/download/6080/epub/6080.epub" class="meta-pill meta-link">EPUB (1.4 KiB)</a>
          <a href="/download/6080/pdf/6080.pdf" class="meta-pill meta-link">PDF (2.0 MiB)</a>
        </span></div>
        <div class="tags meta-chip"><a href="/category/stored/180" data-tag="Anthology">Anthology</a>
          <a href="/category/stored/179" data-tag="Essays, Collected">Essays, Collected</a></div>
        """
        let details = try #require(try BookPageParser.details(html, bookID: 6080))
        #expect(details.uuid == "13b463e6-57dc-4b5d-8af2-f64cfa5fba8d")
        #expect(details.formats == [RemoteFormat(format: "EPUB", size: 1434, modified: nil),
                                    RemoteFormat(format: "PDF", size: 2_097_152, modified: nil)])
        #expect(details.rating == 7)
        #expect(details.tags == ["Anthology", "Essays, Collected"])
        #expect(details.authors == ["Du Bois, W. E. B."])
        #expect(try BookPageParser.details("<html><title>404</title></html>", bookID: 1) == nil)
    }
}
