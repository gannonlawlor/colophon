import CWAClient
import Foundation

/// A minimal CWA imitation for app-level tests: login, /me, a three-book listing, empty OPDS feeds.
final class FakeServerTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var loggedIn = false
    private var _cookieClears = 0
    private var _logins = 0
    var password = "secret"

    var cookieClears: Int { lock.withLock { _cookieClears } }
    var logins: Int { lock.withLock { _logins } }

    static let emptyFeed = Data("""
        <?xml version="1.0" encoding="UTF-8"?><feed xmlns="http://www.w3.org/2005/Atom"><title>x</title></feed>
        """.utf8)

    static let listing = Data("""
        {"total": 3, "totalNotFiltered": 3, "rows": [
          {"id": 3, "uuid": "u3", "title": "Emma", "sort": "Emma", "authors": "Jane Austen", "author_sort": "Austen, Jane",
           "series": "", "series_index": 1.0, "tags": "", "publishers": "", "languages": "English", "comments": "",
           "has_cover": 1, "atom_timestamp": "2026-12-09T01:51:13+00:00", "is_archived": false, "read_status": false, "data": "Emma"},
          {"id": 2, "uuid": "u2", "title": "Pride and Prejudice", "sort": "Pride and Prejudice", "authors": "Jane Austen",
           "author_sort": "Austen, Jane", "series": "", "series_index": 1.0, "tags": "Love stories", "publishers": "",
           "languages": "English", "comments": "", "has_cover": 1, "atom_timestamp": "2026-12-09T01:51:12+00:00",
           "is_archived": false, "read_status": true, "data": "P"},
          {"id": 1, "uuid": "u1", "title": "Dracula", "sort": "Dracula", "authors": "Bram Stoker", "author_sort": "Stoker, Bram",
           "series": "", "series_index": 1.0, "tags": "", "publishers": "", "languages": "English", "comments": "",
           "has_cover": 1, "atom_timestamp": "2026-12-09T01:51:11+00:00", "is_archived": false, "read_status": false, "data": "D"}
        ]}
        """.utf8)

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let path = url.path
        let method = request.httpMethod ?? "GET"
        func html(_ body: String, status: Int = 200) -> HTTPResponse {
            HTTPResponse(statusCode: status, headers: ["Content-Type": "text/html"], body: Data(body.utf8), url: url)
        }
        func json(_ body: Data) -> HTTPResponse {
            HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], body: body, url: url)
        }
        func xml(_ body: Data) -> HTTPResponse {
            HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/atom+xml"], body: body, url: url)
        }
        let loginPage = #"<form action="/login"><input name="csrf_token" value="t"><input name="username"><input type="password" name="password"></form>"#

        return lock.withLock {
            switch (method, path) {
            case ("GET", "/health"):
                return json(Data(#"{"status": "ok", "version": "CWA/v4.0.8"}"#.utf8))
            case ("GET", "/login"):
                return html(loginPage)
            case ("POST", "/login"):
                _logins += 1
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                guard body.contains("password=\(password)") else {
                    return html(#"<div id="flash_danger">Wrong Username or Password</div>"# + loginPage)
                }
                loggedIn = true
                return HTTPResponse(statusCode: 302, headers: ["Location": "/"], url: url)
            case (_, "/logout"):
                loggedIn = false
                return HTTPResponse(statusCode: 302, headers: ["Location": "/login"], url: url)
            default:
                break
            }
            if path.hasPrefix("/opds") || path.hasPrefix("/ajax/book/") {
                return path.hasPrefix("/opds") ? xml(Self.emptyFeed) : json(Data())
            }
            guard loggedIn else {
                return HTTPResponse(statusCode: 302, headers: ["Location": "/login?next=\(path)"], url: url)
            }
            switch path {
            case "/me":
                return html(#"<a id="top_user">me</a><input id="btn-upload" type="file"><input name="csrf_token" value="t"><script>window.cwaUserData = {}; window.cwaUserData.canEditBooks = true;</script>"#)
            case "/ajax/listbooks":
                let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "offset" }?.value.flatMap(Int.init) ?? 0
                return json(offset == 0 ? Self.listing : Data(#"{"total": 3, "totalNotFiltered": 3, "rows": []}"#.utf8))
            case let book where book.hasPrefix("/book/"):
                return html(#"<a href="/download/1/epub/1.epub">EPUB</a>"#)
            default:
                return html("<title>404</title>", status: 404)
            }
        }
    }

    func clearCookies() async {
        lock.withLock {
            _cookieClears += 1
            loggedIn = false
        }
    }
}
