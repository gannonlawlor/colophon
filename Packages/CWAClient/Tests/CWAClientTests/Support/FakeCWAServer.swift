import Foundation
@testable import CWAClient

/// A tiny in-process imitation of the CWA auth behaviour recorded in Phase 0: login form with
/// CSRF, 302 to /login when logged out, CSRF-checked POSTs, server-side rate limit.
final class FakeCWAServer: @unchecked Sendable {
    private let lock = NSLock()
    var password = "secret"
    var loggedIn = false
    var csrf = "token-1"
    var loginPosts = 0
    var serverRateLimited = false
    var listbooksBody = Data(#"{"total": 0, "totalNotFiltered": 0, "rows": []}"#.utf8)
    /// Book uuids on OPDS shelf 7, and the server's books-per-page setting.
    var shelfSeven: [String] = []
    var booksPerPage = 60
    var opdsShelfOffsets: [Int] = []
    /// Strong session protection mid-flight: the next request to this path (counted from 1)
    /// finds the session gone, as after a change of network.
    var dropSessionOnRequest: (path: String, number: Int)?
    private var pathHits: [String: Int] = [:]

    // MARK: Server variants (capability probes)

    /// What this server offers. The defaults are CWA 4.0.8 with Kobo sync on.
    struct Features {
        var singleFieldEdits = true
        var toggleRoutes = true
        var opds = true
        var magicShelves = true
        var bookDetailsRoute = true
        var koboSync = true
        var cwaAdminRoutes = true
        var metadataProviders = true
    }
    var features = Features()
    /// The version `/health` reports.
    var version = "CWA/v4.0.8"
    /// Every request the server saw, as "METHOD path".
    private(set) var requestLog: [String] = []

    // MARK: Per-account book state (one book), for the value routes

    /// CWA 4.0.8: `/ajax/editbooks/is_archived` toggles on anything but "True" and `read_status`
    /// "False" marks a never-read book read. Off: a later server that sets the value.
    var stateValueRoutesToggle = true
    var bookIsRead = false
    var bookHasReadRecord = false
    var bookIsArchived = false

    /// CWA's answer to a missing two-segment path: a permanent redirect to the same path with a
    /// trailing slash (the catch-all route's `/<data>/<sort_param>/` variant).
    static func slashRedirect(_ path: String, url: URL) -> HTTPResponse {
        HTTPResponse(statusCode: 308, headers: ["Location": "http://cwa.test\(path)/", "Content-Type": "text/html"],
                     body: Data("<p>Redirecting</p>".utf8), url: url)
    }

    /// CWA's answer to a GET of a POST-only route (or any unknown path of two to four segments)
    /// for a signed-in user: the catch-all route's library page.
    static let catchAllPage = "<html><head><title>Calibre-Web Automated | Books (2)</title></head><body><h2>Books (2)</h2></body></html>"

    func mutate(_ body: (FakeCWAServer) -> Void) {
        lock.withLock { body(self) }
    }

    func expireSession() {
        mutate { $0.loggedIn = false }
    }

    func rotateCSRF(_ value: String) {
        mutate { $0.csrf = value }
    }

    var loginPostCount: Int { lock.withLock { loginPosts } }

    lazy var transport: StubTransport = StubTransport { [unowned self] request in
        try self.lock.withLock { try self.respond(request) }
    }

    private func respond(_ request: URLRequest) throws -> HTTPResponse {
        let url = request.url ?? URL(string: "http://cwa.test/")!
        let path = url.path
        let method = request.httpMethod ?? "GET"
        requestLog.append("\(method) \(path)")
        let loginPage = """
        <html><body><form action="/login" method="post">
        <input type="hidden" name="csrf_token" value="\(csrf)">
        <input name="username"><input type="password" name="password"></form>
        <script>window.cwaUserData = {}; window.cwaUserData.canEditBooks = false;</script></body></html>
        """
        switch (method, path) {
        case ("GET", "/health"):
            return .json(Data(#"{"status": "ok", "version": "\#(version)"}"#.utf8), url: url)
        case ("GET", "/login"):
            return .html(loginPage, url: url)
        case ("POST", "/login"):
            loginPosts += 1
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if serverRateLimited {
                return .html(loginPage.replacingOccurrences(of: "<body>", with: "<body><div id=\"flash_danger\">Please wait one minute before next login</div>"),
                             url: url, headers: ["Retry-After": "60", "X-RateLimit-Remaining": "0"])
            }
            guard body.contains("csrf_token=\(csrf)") else { return .html("<title>400 Bad Request</title>", status: 400, url: url) }
            guard body.contains("password=\(password)") else {
                return .html(loginPage.replacingOccurrences(of: "<body>", with: "<body><div id=\"flash_danger\">Wrong Username or Password</div>"), url: url)
            }
            loggedIn = true
            return .redirect(to: "/", url: url)
        case ("GET", "/opds/shelf/7"):
            // CWA's arithmetic: page = offset / per_page + 1 (a float), then offset = int(per_page * (page - 1)).
            let requested = Int(url.query?.split(separator: "=").last ?? "0") ?? 0
            opdsShelfOffsets.append(requested)
            let page = Double(requested) / Double(booksPerPage) + 1
            let start = Int(Double(booksPerPage) * (page - 1))
            let slice = shelfSeven.dropFirst(start).prefix(booksPerPage)
            let next = start + booksPerPage < shelfSeven.count
                ? "<link rel=\"next\" href=\"/opds/shelf/7?offset=\(start + booksPerPage)\" type=\"application/atom+xml\"/>" : ""
            let entries = slice.map { uuid in
                "<entry><title>Book \(uuid)</title><id>urn:uuid:\(uuid)</id><author><name>A</name></author></entry>"
            }.joined()
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/atom+xml"],
                                body: Data("<feed xmlns=\"http://www.w3.org/2005/Atom\"><id>urn:uuid:feed</id>\(next)\(entries)</feed>".utf8), url: url)
        // As CWA 4.0.8 (checked live): Flask answers OPTIONS itself, before any login check, with
        // the methods of every matching rule; the catch-all `/<data>/<sort_param>/<book_id>` GET
        // route matches too, so a POST-only route lists POST and a missing one does not.
        case ("OPTIONS", let route) where route.hasPrefix("/ajax/editbooks/"):
            return .html("", url: url, headers: ["Allow": features.singleFieldEdits ? "POST, HEAD, GET, OPTIONS" : "HEAD, GET, OPTIONS"])
        case ("OPTIONS", let route) where route.hasPrefix("/ajax/toggleread/") || route.hasPrefix("/ajax/togglearchived/"):
            return .html("", url: url, headers: ["Allow": features.toggleRoutes ? "POST, HEAD, GET, OPTIONS" : "HEAD, GET, OPTIONS"])
        case ("OPTIONS", _):
            return .html("", url: url, headers: ["Allow": "HEAD, GET, OPTIONS"])
        case ("GET", "/opds"):
            guard features.opds else { return .html("<title>404</title>", status: 404, url: url) }
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/atom+xml"],
                                body: Data("<feed xmlns=\"http://www.w3.org/2005/Atom\"><id>urn:uuid:root</id></feed>".utf8), url: url)
        case ("GET", "/opds/magicshelfindex"):
            guard features.magicShelves else { return Self.slashRedirect(path, url: url) }
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/atom+xml"],
                                body: Data("<feed xmlns=\"http://www.w3.org/2005/Atom\"><id>urn:uuid:magic</id></feed>".utf8), url: url)
        case ("GET", "/opds/shelfindex"):
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/atom+xml"],
                                body: Data("<feed xmlns=\"http://www.w3.org/2005/Atom\"><id>urn:uuid:shelves</id></feed>".utf8), url: url)
        case ("GET", let route) where route.hasPrefix("/ajax/book/"):
            // Missing: a plain 404 here. On a CWA-shaped server the catch-all route would send a
            // Basic-only request to the login page instead, which leaves the capability unknown.
            guard features.bookDetailsRoute else { return .html("<title>404</title>", status: 404, url: url) }
            return .json(Data(#"{"id": 2, "uuid": "uuid-2", "formats": [], "rating": 0}"#.utf8), url: url)
        case (_, "/logout"):
            loggedIn = false
            return .redirect(to: "/login", url: url)
        default:
            break
        }
        pathHits[path, default: 0] += 1
        if let drop = dropSessionOnRequest, drop.path == path, drop.number == pathHits[path] {
            loggedIn = false
            dropSessionOnRequest = nil
        }
        guard loggedIn else { return .redirect(to: "/login?next=\(path)", url: url) }
        switch (method, path) {
        case ("GET", "/me"):
            let kobo = features.koboSync ? "<a href=\"/kobo_auth/generate_auth_token/1\">Create/View</a>" : ""
            return .html("""
            <html><body>\(kobo)<a id="top_user" href="/me">me</a><input id="btn-upload" name="btn-upload" type="file">
            <form><input type="hidden" name="csrf_token" value="\(csrf)"></form>
            <script>window.cwaUserData = {}; window.cwaUserData.canEditBooks = true;</script></body></html>
            """, url: url)
        case ("GET", "/duplicates/status"):
            guard features.cwaAdminRoutes else { return Self.slashRedirect(path, url: url) }
            return .json(Data(#"{"count": 0}"#.utf8), url: url)
        case ("GET", "/metadata/provider"):
            guard features.metadataProviders else { return Self.slashRedirect(path, url: url) }
            return .json(Data(#"[{"name": "Kobo", "active": true, "initial": true, "id": "kobo", "globally_enabled": true}]"#.utf8), url: url)
        case ("GET", "/ajax/listbooks"):
            return .json(listbooksBody, url: url)
        case ("GET", let cover) where cover.hasPrefix("/cover/"):
            if cover.hasPrefix("/cover/99/") {
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "image/svg+xml"], body: Data("<svg/>".utf8), url: url)
            }
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "image/webp"], body: Data("WEBP\(cover)".utf8), url: url)
        case ("GET", "/download/2/epub"):
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/epub+zip",
                                                           "Content-Disposition": "attachment; filename=Pride_and_Prejudice.epub"],
                                body: Data(repeating: 7, count: 4_096), url: url)
        case ("GET", "/download/3/epub"):
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/epub+zip"], body: Data("emma".utf8), url: url)
        case ("GET", "/download/4/epub"):
            return .html("<title>403 Forbidden</title>", status: 403, url: url)
        case ("GET", let route) where route.hasPrefix("/ajax/editbooks/") || route.hasPrefix("/ajax/toggle"):
            return .html(Self.catchAllPage, url: url)
        case ("POST", _):
            guard request.value(forHTTPHeaderField: "X-CSRFToken") == csrf else {
                return .html("<title>Calibre-Web Automated | HTTP Error (Error 400)</title>", status: 400, url: url)
            }
            if path == "/upload" { return .json(Data(#"{"location": "/tasks"}"#.utf8), url: url) }
            if path == "/metadata/search" { return .json(Data("[]".utf8), url: url) }
            if path == "/ajax/editbooks/read_status" || path == "/ajax/editbooks/is_archived" {
                let value = String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("value=True")
                if path.hasSuffix("read_status") {
                    bookIsRead = stateValueRoutesToggle && !bookHasReadRecord ? true : value
                    bookHasReadRecord = true
                } else {
                    bookIsArchived = stateValueRoutesToggle && !value ? !bookIsArchived : value
                }
                return HTTPResponse(statusCode: 200, headers: [:], body: Data(), url: url)
            }
            return .json(Data(#"{"success": true, "newValue": "x"}"#.utf8), url: url)
        default:
            return .html("<title>404</title>", status: 404, url: url)
        }
    }
}
