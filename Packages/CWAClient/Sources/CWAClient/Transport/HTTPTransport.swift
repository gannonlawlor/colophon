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

/// Download progress: bytes received so far and the expected total when the server sent one.
public typealias DownloadProgressHandler = @Sendable (_ received: Int64, _ expected: Int64?) -> Void

/// Sends one request and returns the response without following redirects.
/// `URLSessionTransport` is the real implementation; tests substitute a stub.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
    /// Drops every stored cookie (sign-out).
    func clearCookies() async
    /// Drops the cookies of one host (before a fresh login there: the sessions other addresses of
    /// the same profile hold, and other servers' cookies, are kept).
    func clearCookies(forHost host: String) async
    /// Stores cookies obtained elsewhere (a browser sign-in).
    func addCookies(_ cookies: [HTTPCookie]) async
    /// The stored cookies that apply to a host (the host's own and its parent domains').
    func cookies(forHost host: String) async -> [HTTPCookie]
    /// Streams the response body to a temporary file the caller owns (and must move or delete),
    /// reporting progress. The returned response has an empty `body`.
    func download(_ request: URLRequest, progress: @escaping DownloadProgressHandler) async throws -> (HTTPResponse, URL)
}

extension HTTPTransport {
    /// Default for transports without per-host cookies (test stubs): everything.
    public func clearCookies(forHost host: String) async {
        await clearCookies()
    }

    /// Default for transports without a cookie storage (test stubs record nothing).
    public func addCookies(_ cookies: [HTTPCookie]) async {}

    public func cookies(forHost host: String) async -> [HTTPCookie] { [] }

    /// Default for transports without streaming (test stubs): `send`, then write the body to a file.
    public func download(_ request: URLRequest, progress: @escaping DownloadProgressHandler) async throws -> (HTTPResponse, URL) {
        var response = try await send(request)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("colophon-download-\(UUID().uuidString)")
        try response.body.write(to: file)
        progress(Int64(response.body.count), Int64(response.body.count))
        response.body = Data()
        return (response, file)
    }
}

/// `HTTPTransport` over a dedicated `URLSession` with its own cookie storage.
public final class URLSessionTransport: HTTPTransport {
    /// The cookie storage this transport's session uses. Sign-out clears it.
    public let cookieStorage: HTTPCookieStorage
    /// Certificates trusted on first use (self-signed servers); `nil` accepts only what the
    /// system trusts.
    public let trust: CertificateTrustStore?
    private let session: URLSession

    /// - Parameter cookieStorage: where session cookies live. Pass a persistent storage (the app
    ///   uses its App Group's cookie storage) to keep the session across launches; the default is
    ///   an in-memory storage private to this transport.
    public init(cookieStorage: HTTPCookieStorage? = nil, trust: CertificateTrustStore? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        let storage = cookieStorage ?? configuration.httpCookieStorage ?? HTTPCookieStorage()
        configuration.httpCookieStorage = storage
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        self.cookieStorage = storage
        self.trust = trust
        self.session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(trust: trust), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await certificateChecked(request) { try await session.data(for: request) }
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

    public func download(_ request: URLRequest, progress: @escaping DownloadProgressHandler) async throws -> (HTTPResponse, URL) {
        let delegate = DownloadProgressDelegate(progress: progress, trust: trust)
        let (location, response) = try await certificateChecked(request) { try await session.download(for: request, delegate: delegate) }
        guard let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: location)
            throw CWAError.network(.init(code: 0, description: "Not an HTTP response"))
        }
        // The system may remove its file once this call returns; move it somewhere we own.
        let owned = FileManager.default.temporaryDirectory.appendingPathComponent("colophon-download-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: location, to: owned)
        if let size = (try? FileManager.default.attributesOfItem(atPath: owned.path)[.size] as? NSNumber)?.int64Value {
            progress(size, size)
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                headers[key.lowercased()] = value
            }
        }
        return (HTTPResponse(statusCode: http.statusCode, headers: headers, url: http.url ?? request.url ?? owned), owned)
    }

    /// Runs `operation`, turning a certificate failure the trust store refused into its error.
    private func certificateChecked<T>(_ request: URLRequest, _ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as URLError where Self.isCertificateError(error) {
            throw trust?.error(for: request.url) ?? error
        }
    }

    static func isCertificateError(_ error: URLError) -> Bool {
        [.serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
         .serverCertificateNotYetValid, .secureConnectionFailed].contains(error.code)
    }

    /// Removes every cookie (sign-out).
    public func clearCookies() async {
        for cookie in cookieStorage.cookies ?? [] {
            cookieStorage.deleteCookie(cookie)
        }
    }

    /// Removes the cookies a request to `host` would carry.
    public func clearCookies(forHost host: String) async {
        for cookie in cookieStorage.cookies ?? [] where Self.cookie(cookie, appliesTo: host) {
            cookieStorage.deleteCookie(cookie)
        }
    }

    public func cookies(forHost host: String) async -> [HTTPCookie] {
        (cookieStorage.cookies ?? []).filter { Self.cookie($0, appliesTo: host) }
    }

    public func addCookies(_ cookies: [HTTPCookie]) async {
        for cookie in cookies { cookieStorage.setCookie(cookie) }
    }

    /// Whether a cookie's domain covers `host` (exact, or a leading-dot domain suffix).
    public static func cookie(_ cookie: HTTPCookie, appliesTo host: String) -> Bool {
        let domain = cookie.domain.lowercased()
        let host = host.lowercased()
        if domain == host { return true }
        let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return bare == host || host.hasSuffix("." + bare)
    }
}

/// Per-download delegate: reports progress by observing the task's `Progress` (download-delegate
/// callbacks are not delivered to the task delegate of an async `download(for:delegate:)`), and,
/// like the session's delegate, refuses redirects (a 302 to `/login` must reach the session's
/// logged-out handling).
private final class DownloadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let progress: DownloadProgressHandler
    let trust: CertificateTrustStore?
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?

    init(progress: @escaping DownloadProgressHandler, trust: CertificateTrustStore?) {
        self.progress = progress
        self.trust = trust
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        trust?.handle(challenge) ?? (.performDefaultHandling, nil)
    }

    deinit {
        observation?.invalidate()
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let handler = progress
        let observation = task.progress.observe(\.completedUnitCount) { [weak task] _, _ in
            guard let task else { return }
            let expected = task.countOfBytesExpectedToReceive
            handler(task.countOfBytesReceived, expected > 0 ? expected : nil)
        }
        lock.withLock { self.observation = observation }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let trust: CertificateTrustStore?

    init(trust: CertificateTrustStore?) {
        self.trust = trust
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        trust?.handle(challenge) ?? (.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        trust?.handle(challenge) ?? (.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
