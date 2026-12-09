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
        let loginPage = """
        <html><body><form action="/login" method="post">
        <input type="hidden" name="csrf_token" value="\(csrf)">
        <input name="username"><input type="password" name="password"></form>
        <script>window.cwaUserData = {}; window.cwaUserData.canEditBooks = false;</script></body></html>
        """
        switch (method, path) {
        case ("GET", "/health"):
            return .json(Data(#"{"status": "ok", "version": "CWA/v4.0.8"}"#.utf8), url: url)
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
            return .html("""
            <html><body><a id="top_user" href="/me">me</a><input id="btn-upload" name="btn-upload" type="file">
            <form><input type="hidden" name="csrf_token" value="\(csrf)"></form>
            <script>window.cwaUserData = {}; window.cwaUserData.canEditBooks = true;</script></body></html>
            """, url: url)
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
        case ("POST", _):
            guard request.value(forHTTPHeaderField: "X-CSRFToken") == csrf else {
                return .html("<title>Calibre-Web Automated | HTTP Error (Error 400)</title>", status: 400, url: url)
            }
            if path == "/upload" { return .json(Data(#"{"location": "/tasks"}"#.utf8), url: url) }
            if path == "/metadata/search" { return .json(Data("[]".utf8), url: url) }
            return .json(Data(#"{"success": true, "newValue": "x"}"#.utf8), url: url)
        default:
            return .html("<title>404</title>", status: 404, url: url)
        }
    }
}
