#if SHELFMARK
import Foundation

/// A received response. Redirects are not followed.
public struct ShelfmarkHTTPResponse: Sendable, Equatable {
    public var statusCode: Int
    /// Header fields with lower-cased names.
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        self.body = body
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }
}

/// Sends one request. `ShelfmarkURLSessionTransport` is the real one; tests and the UI-test
/// stub server substitute their own.
public protocol ShelfmarkTransport: Sendable {
    func send(_ request: URLRequest) async throws -> ShelfmarkHTTPResponse
    /// Drops the session cookie (sign-out, before a fresh login).
    func clearCookies() async
}

/// `ShelfmarkTransport` over its own `URLSession` and its own in-memory cookie storage, so the
/// Shelfmark session never mixes with the CWA session (both can live on the same host).
public final class ShelfmarkURLSessionTransport: ShelfmarkTransport {
    public let cookieStorage: HTTPCookieStorage
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        let storage = configuration.httpCookieStorage ?? HTTPCookieStorage()
        configuration.httpCookieStorage = storage
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        cookieStorage = storage
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func send(_ request: URLRequest) async throws -> ShelfmarkHTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ShelfmarkError.network("Not an HTTP response")
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
        }
        return ShelfmarkHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
    }

    public func clearCookies() async {
        for cookie in cookieStorage.cookies ?? [] { cookieStorage.deleteCookie(cookie) }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
#endif
