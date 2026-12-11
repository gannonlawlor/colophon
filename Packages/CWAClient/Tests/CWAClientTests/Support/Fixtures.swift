import Foundation
@testable import CWAClient

/// Loads the Phase 0 recordings from `Fixtures/cwa-4.0.8/` at the repository root.
enum Fixtures {
    static let root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Support
        .deletingLastPathComponent() // CWAClientTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // CWAClient
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent() // repo
        .appendingPathComponent("Fixtures/cwa-4.0.8")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(path))
    }

    static func text(_ path: String) throws -> String {
        String(decoding: try data(path), as: UTF8.self)
    }

    /// A page recorded on another CWA version (`Fixtures/cwa-<version>/`, the version matrix:
    /// docs/COMPATIBILITY.md). Only pages that differ from 4.0.8 are recorded.
    static func text(_ path: String, version: String) throws -> String {
        let url = root.deletingLastPathComponent().appendingPathComponent("cwa-\(version)/\(path)")
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    /// Fixtures written by the spike's `resp_summary` wrap the body as `{"status", …, "json": …}`.
    static func wrappedJSON(_ path: String) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: try data(path)) as? [String: Any]
        guard let body = object?["json"] else { throw FixtureError.missing(path) }
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// `listbooks/interesting_rows.json` maps a short name to a row; returns a listbooks page with it.
    static func interestingRowPage(_ name: String) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: try data("listbooks/interesting_rows.json")) as? [String: Any]
        guard let row = object?[name] else { throw FixtureError.missing(name) }
        return try JSONSerialization.data(withJSONObject: ["total": 1, "totalNotFiltered": 1, "rows": [row]])
    }

    enum FixtureError: Error {
        case missing(String)
    }
}

/// A scripted `HTTPTransport`: answers each request with the handler and records what was sent.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> HTTPResponse

    private let lock = NSLock()
    private var handler: Handler
    private var _requests: [URLRequest] = []
    private var _cookieClears = 0

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [URLRequest] { lock.withLock { _requests } }
    var cookieClears: Int { lock.withLock { _cookieClears } }

    func paths(method: String? = nil) -> [String] {
        requests.filter { method == nil || $0.httpMethod == method }.compactMap { $0.url?.path }
    }

    func setHandler(_ handler: @escaping Handler) {
        lock.withLock { self.handler = handler }
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let handler = lock.withLock { () -> Handler in
            _requests.append(request)
            return self.handler
        }
        return try handler(request)
    }

    func clearCookies() async {
        lock.withLock { _cookieClears += 1 }
    }
}

extension HTTPResponse {
    static func html(_ text: String, status: Int = 200, url: URL = URL(string: "http://cwa.test/")!, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: ["Content-Type": "text/html; charset=utf-8"].merging(headers) { $1 }, body: Data(text.utf8), url: url)
    }

    static func json(_ data: Data, status: Int = 200, url: URL = URL(string: "http://cwa.test/")!) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: ["Content-Type": "application/json"], body: data, url: url)
    }

    static func redirect(to location: String, url: URL = URL(string: "http://cwa.test/")!) -> HTTPResponse {
        HTTPResponse(statusCode: 302, headers: ["Location": location, "Content-Type": "text/html"], body: Data("<p>Redirecting</p>".utf8), url: url)
    }
}
