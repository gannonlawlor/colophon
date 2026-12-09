import Foundation

/// A received response, with redirects *not* followed (CWA signals an expired session with a 302).
public struct HTTPResponse: Sendable, Equatable {
    public var statusCode: Int
    /// Header fields with lower-cased names.
    public var headers: [String: String]
    public var body: Data
    public var url: URL

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data(), url: URL) {
        self.statusCode = statusCode
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        self.body = body
        self.url = url
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public var contentType: String {
        header("content-type")?.lowercased() ?? ""
    }

    public var isRedirect: Bool {
        (300...399).contains(statusCode)
    }

    var bodyText: String {
        String(decoding: body, as: UTF8.self)
    }
}

/// Sends one request and returns the response without following redirects.
/// `URLSessionTransport` is the real implementation; tests substitute a stub.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
    /// Drops every stored cookie (before a fresh login and on sign-out).
    func clearCookies() async
}

/// `HTTPTransport` over a dedicated `URLSession` with its own cookie storage.
public final class URLSessionTransport: HTTPTransport {
    /// The cookie storage this transport's session uses. Sign-out clears it.
    public let cookieStorage: HTTPCookieStorage
    private let session: URLSession

    /// - Parameter cookieStorage: where session cookies live. Pass a persistent storage (the app
    ///   uses its App Group's cookie storage) to keep the session across launches; the default is
    ///   an in-memory storage private to this transport.
    public init(cookieStorage: HTTPCookieStorage? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        let storage = cookieStorage ?? configuration.httpCookieStorage ?? HTTPCookieStorage()
        configuration.httpCookieStorage = storage
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        self.cookieStorage = storage
        self.session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CWAError.network(.init(code: 0, description: "Not an HTTP response"))
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                headers[key.lowercased()] = value
            }
        }
        return HTTPResponse(statusCode: http.statusCode, headers: headers, body: data, url: http.url ?? request.url ?? URL(fileURLWithPath: "/"))
    }

    /// Removes every cookie (sign-out).
    public func clearCookies() async {
        for cookie in cookieStorage.cookies ?? [] {
            cookieStorage.deleteCookie(cookie)
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
