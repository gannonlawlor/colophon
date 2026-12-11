import CWAClient
import Foundation

/// A minimal CWA imitation for app-level tests: login, /me, a three-book listing, empty OPDS feeds.
final class FakeServerTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var loggedIn = false
    private var _cookieClears = 0
    private var _logins = 0
    var password = "secret"
    /// The version `/health` reports.
    var version = "CWA/v4.0.8"
    private var _writes: [String] = []
    /// POSTs other than the login, as paths.
    var writes: [String] { lock.withLock { _writes } }
    /// The series number the edit form shows for every book (`/ajax/editbooks/series_index` sets it).
    private var seriesIndex = "1"

    /// `/ajax/book/` requests fail at the network level (an app suspended mid-pass).
    var failDetails = false
    private var _requests: [String] = []
    /// Every request's path, in order.
    var requests: [String] { lock.withLock { _requests } }
    var cookieClears: Int { lock.withLock { _cookieClears } }
    var logins: Int { lock.withLock { _logins } }
    /// A session made outside the app's requests (a web-page sign-in whose cookies were adopted).
    func signInByWebPage() { lock.withLock { loggedIn = true } }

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
        if path.hasPrefix("/ajax/book/"), lock.withLock({ failDetails }) {
            lock.withLock { _requests.append(path) }
            throw URLError(.networkConnectionLost)
        }
        let loginPage = #"<form action="/login"><input name="csrf_token" value="t"><input name="username"><input type="password" name="password"></form>"#

        return lock.withLock {
            _requests.append(path)
            switch (method, path) {
            case ("GET", "/health"):
                return json(Data(#"{"status": "ok", "version": "\#(version)"}"#.utf8))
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
            case ("OPTIONS", let route) where route.hasPrefix("/ajax/editbooks/") || route.hasPrefix("/ajax/toggle"):
                // As CWA 4.0.8: Flask lists the methods of every matching rule (POST-only routes exist).
                return HTTPResponse(statusCode: 200, headers: ["Allow": "POST, HEAD, GET, OPTIONS"], url: url)
            default:
                break
            }
            if path.hasPrefix("/opds") || path.hasPrefix("/ajax/book/") {
                return path.hasPrefix("/opds") ? xml(Self.emptyFeed) : json(Data())
            }
            guard loggedIn else {
                return HTTPResponse(statusCode: 302, headers: ["Location": "/login?next=\(path)"], url: url)
            }
            if method == "POST" {
                _writes.append(path)
                if path == "/ajax/editbooks/series_index" {
                    let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                    seriesIndex = body.split(separator: "&").first { $0.hasPrefix("value=") }.map { String($0.dropFirst(6)) } ?? seriesIndex
                }
                return json(Data(#"{"success": true}"#.utf8))
            }
            switch path {
            case "/metadata/provider":
                return json(Data(#"[{"name": "Kobo", "active": true, "initial": true, "id": "kobo", "globally_enabled": true}]"#.utf8))
            case let form where form.hasPrefix("/admin/book/"):
                return html(Self.editForm(seriesIndex: seriesIndex))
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

    /// An edit form with every field the full-form protector needs (an empty book).
    static func editForm(seriesIndex: String) -> String {
        """
        <form id="book_edit_frm"><input name="csrf_token" value="t"><input name="title" value="Emma">
        <input name="authors" value="Jane Austen"><input name="tags" value=""><input name="series" value="">
        <input name="series_index" value="\(seriesIndex)"><input name="rating" value=""><input name="cover_url" value="">
        <input name="pubdate" value=""><input name="publisher" value=""><input name="languages" value="English">
        <textarea name="comments"></textarea></form>
        """
    }

    func clearCookies() async {
        lock.withLock {
            _cookieClears += 1
            loggedIn = false
        }
    }
}
