#if SHELFMARK
import Foundation
@testable import ShelfmarkClient

/// Loads `Fixtures/shelfmark-1.8.0/` at the repository root.
enum Fixtures {
    static let root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Support
        .deletingLastPathComponent() // ShelfmarkClientTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // ShelfmarkClient
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent() // repo
        .appendingPathComponent("Fixtures/shelfmark-1.8.0")

    static func live(_ path: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("live/\(path).json"))
    }

    static func derived(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("source-derived/\(name).json"))
    }
}

/// A scripted transport: answers each request with the handler and records what was sent.
final class StubTransport: ShelfmarkTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> ShelfmarkHTTPResponse

    private let lock = NSLock()
    private let handler: Handler
    private var _requests: [URLRequest] = []
    private var _cookieClears = 0

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [URLRequest] { lock.withLock { _requests } }
    var cookieClears: Int { lock.withLock { _cookieClears } }
    var paths: [String] { requests.compactMap { $0.url?.path } }

    func send(_ request: URLRequest) async throws -> ShelfmarkHTTPResponse {
        lock.withLock { _requests.append(request) }
        return try handler(request)
    }

    func clearCookies() async {
        lock.withLock { _cookieClears += 1 }
    }

    static func json(_ status: Int = 200, _ data: Data) -> ShelfmarkHTTPResponse {
        ShelfmarkHTTPResponse(statusCode: status, headers: ["Content-Type": "application/json"], body: data)
    }

    static func json(_ status: Int = 200, _ text: String) -> ShelfmarkHTTPResponse {
        json(status, Data(text.utf8))
    }
}

/// A clock that only moves when something sleeps on it.
final class FakeClock: ShelfmarkClock, @unchecked Sendable {
    private let lock = NSLock()
    private var _now = Date(timeIntervalSince1970: 1_800_000_000)
    private var _sleeps: [TimeInterval] = []

    var now: Date { lock.withLock { _now } }
    var sleeps: [TimeInterval] { lock.withLock { _sleeps } }

    func sleep(seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        lock.withLock {
            _sleeps.append(seconds)
            _now = _now.addingTimeInterval(seconds)
        }
    }
}

/// A thread-safe counter for handlers.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
    var count: Int { lock.withLock { value } }
}

func body(_ request: URLRequest) -> [String: ShelfmarkJSON] {
    guard let data = request.httpBody, let value = try? JSONDecoder().decode(ShelfmarkJSON.self, from: data) else { return [:] }
    return value.object ?? [:]
}

func makeClient(auth: ShelfmarkAuth = .apiKey("k"), headers: [String: String] = [:], url: String = "http://127.0.0.1:18084",
                transport: StubTransport) throws -> ShelfmarkClient {
    ShelfmarkClient(configuration: try ShelfmarkConfiguration(serverURL: url, auth: auth, customHeaders: headers), transport: transport)
}
#endif
