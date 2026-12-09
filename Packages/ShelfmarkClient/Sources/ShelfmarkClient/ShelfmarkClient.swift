#if SHELFMARK
import Foundation

/// One Shelfmark server. Every route in docs/SHELFMARK_API_NOTES.md.
///
/// Auth: an API key goes in a header on every request. With a password, the client signs in
/// on first use, keeps the `shelfmark_session` cookie in its transport, and on a 401 signs in
/// once more and replays the request.
public actor ShelfmarkClient {
    public nonisolated let configuration: ShelfmarkConfiguration
    private let transport: any ShelfmarkTransport
    private var signedIn = false

    public init(configuration: ShelfmarkConfiguration, transport: (any ShelfmarkTransport)? = nil) {
        self.configuration = configuration
        self.transport = transport ?? ShelfmarkURLSessionTransport()
    }

    // MARK: Auth and discovery

    /// `GET /api/health` (no auth).
    public func health() async throws -> ShelfmarkHealth {
        try await decode(ShelfmarkHealth.self, Request(path: "/api/health", authenticated: false))
    }

    /// `GET /api/auth/check` (no auth; ignores the API key).
    public func authCheck() async throws -> ShelfmarkAuthCheck {
        try await decode(ShelfmarkAuthCheck.self, Request(path: "/api/auth/check", authenticated: false))
    }

    /// Signs in with the configured password (`POST /api/auth/login`, remember me).
    public func signIn() async throws {
        guard case .password(let username, let password) = configuration.auth else { return }
        await transport.clearCookies()
        let body: ShelfmarkJSON = .object([
            "username": .string(username), "password": .string(password), "remember_me": .bool(true),
        ])
        let response = try await send(Request(method: "POST", path: "/api/auth/login", body: body, authenticated: false))
        switch response.statusCode {
        case 200..<300:
            signedIn = true
        case 401:
            let error = ShelfmarkServerError.parse(status: 401, body: response.body)
            if error.message?.localizedCaseInsensitiveContains("proxy") == true {
                throw ShelfmarkError.passwordLoginUnavailable(.proxy)
            }
            throw ShelfmarkError.invalidCredentials(error.message ?? "Invalid username or password.")
        case 429:
            throw ShelfmarkError.lockedOut(ShelfmarkServerError.parse(status: 429, body: response.body).message
                ?? "Too many failed sign-in attempts. Try again later.")
        case 403:
            throw ShelfmarkError.passwordLoginUnavailable(.oidc)
        default:
            throw Self.error(for: response)
        }
    }

    /// `POST /api/auth/logout`, then drops the cookie.
    public func signOut() async {
        if case .password = configuration.auth, signedIn {
            _ = try? await send(Request(method: "POST", path: "/api/auth/logout", authenticated: false))
        }
        signedIn = false
        await transport.clearCookies()
    }

    /// `GET /api/users/me/edit-context`: who the key or session acts as.
    public func currentUser() async throws -> ShelfmarkUser {
        try await decode(ShelfmarkUser.self, Request(path: "/api/users/me/edit-context"))
    }

    /// `GET /api/config`.
    public func serverConfig() async throws -> ShelfmarkServerConfig {
        try await decode(ShelfmarkServerConfig.self, Request(path: "/api/config"))
    }

    /// `GET /api/metadata/providers`.
    public func metadataProviders() async throws -> ShelfmarkMetadataProviders {
        try await decode(ShelfmarkMetadataProviders.self, Request(path: "/api/metadata/providers"))
    }

    /// `GET /api/metadata/config` for the configured (or given) provider.
    public func metadataConfig(contentType: ShelfmarkContentType = .ebook, provider: String? = nil) async throws -> ShelfmarkMetadataConfig {
        var query = [URLQueryItem(name: "content_type", value: contentType.rawValue)]
        if let provider { query.append(URLQueryItem(name: "provider", value: provider)) }
        return try await decode(ShelfmarkMetadataConfig.self, Request(path: "/api/metadata/config", query: query))
    }

    /// `GET /api/release-sources`.
    public func releaseSources() async throws -> [ShelfmarkReleaseSource] {
        try await decodeList(ShelfmarkReleaseSource.self, Request(path: "/api/release-sources"))
    }

    /// `GET /api/request-policy`.
    public func requestPolicy() async throws -> ShelfmarkRequestPolicy {
        try await decode(ShelfmarkRequestPolicy.self, Request(path: "/api/request-policy"))
    }

    // MARK: Metadata

    /// `GET /api/metadata/search`.
    public func search(_ query: ShelfmarkSearchQuery) async throws -> ShelfmarkSearchPage {
        if query.isEmpty { return ShelfmarkSearchPage(books: []) }
        return try await decode(ShelfmarkSearchPage.self, Request(path: "/api/metadata/search", query: query.queryItems))
    }

    /// `GET /api/metadata/book/<provider>/<id>`.
    public func book(provider: String, id: String) async throws -> ShelfmarkBook {
        try await decode(ShelfmarkBook.self, Request(path: "/api/metadata/book/\(Self.segment(provider))/\(Self.segment(id))"))
    }

    /// A request for a cover (relative `/api/covers/...` or absolute), with auth headers, for an
    /// image pipeline. Nil for an unusable URL. Absolute URLs on other hosts get no credentials.
    public nonisolated func coverRequest(_ coverURL: String) -> URLRequest? {
        let url: URL?
        if coverURL.hasPrefix("/") {
            url = URL(string: configuration.baseURL.absoluteString + coverURL)
        } else {
            url = URL(string: coverURL)
        }
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        var request = URLRequest(url: url, timeoutInterval: configuration.timeout)
        if url.host == configuration.baseURL.host, url.port == configuration.baseURL.port {
            applyHeaders(to: &request, authenticated: true)
        }
        return request
    }

    /// Cover bytes through this client's session (so session auth works too).
    public func coverData(_ coverURL: String) async throws -> Data {
        guard let request = coverRequest(coverURL) else { throw ShelfmarkError.decoding("Bad cover URL.") }
        let response = try await perform(request, retryAuth: true)
        guard (200..<300).contains(response.statusCode) else { throw Self.error(for: response) }
        return response.body
    }

    // MARK: Releases and queue

    /// `GET /api/releases`. Slow: waits for every source.
    public func releases(_ query: ShelfmarkReleaseQuery) async throws -> ShelfmarkReleaseResults {
        try await decode(ShelfmarkReleaseResults.self, Request(path: "/api/releases", query: query.queryItems,
                                                           timeout: configuration.releaseSearchTimeout))
    }

    /// `POST /api/releases/download`: queues a release. Returns the task id to watch.
    @discardableResult
    public func queue(_ release: ShelfmarkRelease, for book: ShelfmarkBook?, contentType: ShelfmarkContentType = .ebook) async throws -> ShelfmarkQueueResult {
        let body = Self.downloadBody(release: release, book: book, contentType: contentType)
        let response = try await checked(Request(method: "POST", path: "/api/releases/download", body: body))
        let json = ShelfmarkJSONObject(try? ShelfmarkJSONReading.value(response.body))
        return ShelfmarkQueueResult(taskID: release.sourceID, priority: json.int("priority"))
    }

    /// `GET /api/status`.
    public func status() async throws -> ShelfmarkQueue {
        try await decode(ShelfmarkQueue.self, Request(path: "/api/status"))
    }

    /// `GET /api/downloads/active`.
    public func activeDownloadIDs() async throws -> [String] {
        let response = try await checked(Request(path: "/api/downloads/active"))
        return ShelfmarkJSONObject(try ShelfmarkJSONReading.value(response.body)).strings("active_downloads")
    }

    /// `DELETE /api/download/<id>/cancel`.
    public func cancelDownload(id: String) async throws {
        _ = try await checked(Request(method: "DELETE", path: "/api/download/\(Self.segment(id))/cancel"))
    }

    /// `POST /api/download/<id>/retry`.
    public func retryDownload(id: String) async throws {
        _ = try await checked(Request(method: "POST", path: "/api/download/\(Self.segment(id))/retry"))
    }

    // MARK: Activity

    /// `GET /api/activity/snapshot`.
    public func activity() async throws -> ShelfmarkActivity {
        try await decode(ShelfmarkActivity.self, Request(path: "/api/activity/snapshot"))
    }

    /// `POST /api/activity/dismiss` (one) or `/dismiss-many`.
    public func dismiss(_ items: [ShelfmarkActivityItem]) async throws {
        guard !items.isEmpty else { return }
        if items.count == 1 {
            _ = try await checked(Request(method: "POST", path: "/api/activity/dismiss", body: items[0].json))
        } else {
            _ = try await checked(Request(method: "POST", path: "/api/activity/dismiss-many",
                                          body: .object(["items": .array(items.map(\.json))])))
        }
    }

    /// `GET /api/activity/history`.
    public func history(limit: Int = 50, offset: Int = 0) async throws -> [ShelfmarkHistoryEntry] {
        try await decodeList(ShelfmarkHistoryEntry.self, Request(path: "/api/activity/history", query: [
            URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset)),
        ]))
    }

    /// `DELETE /api/activity/history`. Returns how many rows were cleared.
    @discardableResult
    public func clearHistory() async throws -> Int {
        let response = try await checked(Request(method: "DELETE", path: "/api/activity/history"))
        return ShelfmarkJSONObject(try? ShelfmarkJSONReading.value(response.body)).int("cleared_count") ?? 0
    }

    // MARK: Requests

    /// `POST /api/requests`: a book-level request (`release == nil`) or a release-level one.
    /// When the policy allows downloading the server queues the release instead.
    public func createRequest(book: ShelfmarkBook, release: ShelfmarkRelease?, note: String?, contentType: ShelfmarkContentType = .ebook) async throws -> ShelfmarkRequestOutcome {
        let body = Self.requestBody(book: book, release: release, note: note, contentType: contentType)
        let response = try await checked(Request(method: "POST", path: "/api/requests", body: body))
        let value = try ShelfmarkJSONReading.value(response.body)
        let json = ShelfmarkJSONObject(value)
        if json.text("kind") == "download" {
            return .queued(ShelfmarkQueueResult(taskID: json.string("source_id") ?? release?.sourceID ?? "", priority: json.int("priority")))
        }
        return .requested(ShelfmarkRequest(json: json))
    }

    /// `GET /api/requests`: the signed-in user's own requests.
    public func myRequests(status: ShelfmarkRequestStatus? = nil, limit: Int = 100) async throws -> [ShelfmarkRequest] {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let status { query.append(URLQueryItem(name: "status", value: status.rawValue)) }
        return try await decodeList(ShelfmarkRequest.self, Request(path: "/api/requests", query: query))
    }

    /// `DELETE /api/requests/<id>`: cancel one of your own pending requests.
    @discardableResult
    public func cancelRequest(id: Int) async throws -> ShelfmarkRequest {
        try await decode(ShelfmarkRequest.self, Request(method: "DELETE", path: "/api/requests/\(id)"))
    }

    /// `GET /api/admin/requests` (admin).
    public func adminRequests(status: ShelfmarkRequestStatus? = nil) async throws -> [ShelfmarkRequest] {
        let query = status.map { [URLQueryItem(name: "status", value: $0.rawValue)] } ?? []
        return try await decodeList(ShelfmarkRequest.self, Request(path: "/api/admin/requests", query: query))
    }

    /// `GET /api/admin/requests/count` (admin).
    public func adminRequestCounts() async throws -> ShelfmarkRequestCounts {
        try await decode(ShelfmarkRequestCounts.self, Request(path: "/api/admin/requests/count"))
    }

    /// `POST /api/admin/requests/<id>/fulfil` (admin).
    @discardableResult
    public func fulfilRequest(id: Int, with fulfilment: ShelfmarkFulfilment, adminNote: String? = nil) async throws -> ShelfmarkRequest {
        var body: [String: ShelfmarkJSON] = [:]
        switch fulfilment {
        case .asRequested: break
        case .release(let release): body["release_data"] = .object(release.raw)
        case .manual: body["manual_approval"] = .bool(true)
        }
        if let adminNote, !adminNote.isEmpty { body["admin_note"] = .string(adminNote) }
        return try await decode(ShelfmarkRequest.self, Request(method: "POST", path: "/api/admin/requests/\(id)/fulfil", body: .object(body)))
    }

    /// `POST /api/admin/requests/<id>/reject` (admin).
    @discardableResult
    public func rejectRequest(id: Int, adminNote: String? = nil) async throws -> ShelfmarkRequest {
        var body: [String: ShelfmarkJSON] = [:]
        if let adminNote, !adminNote.isEmpty { body["admin_note"] = .string(adminNote) }
        return try await decode(ShelfmarkRequest.self, Request(method: "POST", path: "/api/admin/requests/\(id)/reject", body: .object(body)))
    }

    /// `POST /api/admin/requests/<id>/reopen` (admin).
    @discardableResult
    public func reopenRequest(id: Int) async throws -> ShelfmarkRequest {
        try await decode(ShelfmarkRequest.self, Request(method: "POST", path: "/api/admin/requests/\(id)/reopen", body: .object([:])))
    }

    // MARK: Request bodies (static so tests can check them)

    static func downloadBody(release: ShelfmarkRelease, book: ShelfmarkBook?, contentType: ShelfmarkContentType) -> ShelfmarkJSON {
        var body = release.raw
        body["content_type"] = .string((release.contentType ?? contentType).rawValue)
        body["search_mode"] = .string("universal")
        if let book {
            if body["author"] == nil || body["author"]?.isNull == true { body["author"] = .string(book.authorLine) }
            if let year = book.publishYear { body["year"] = .string(String(year)) }
            if let cover = book.coverURL { body["preview"] = .string(cover) }
            if let series = book.seriesName { body["series_name"] = .string(series) }
            if let position = book.seriesPosition { body["series_position"] = .number(position) }
            if let subtitle = book.subtitle { body["subtitle"] = .string(subtitle) }
        }
        return .object(body)
    }

    static func requestBody(book: ShelfmarkBook, release: ShelfmarkRelease?, note: String?, contentType: ShelfmarkContentType) -> ShelfmarkJSON {
        var body: [String: ShelfmarkJSON] = [
            "book_data": .object(book.requestBookData(contentType: contentType)),
            "release_data": release.map { .object($0.raw) } ?? .null,
            "context": .object([
                "source": .string(release?.source ?? "*"),
                "content_type": .string(contentType.rawValue),
                "request_level": .string(release == nil ? "book" : "release"),
            ]),
        ]
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty { body["note"] = .string(note) }
        return .object(body)
    }

    // MARK: Plumbing

    struct Request {
        var method = "GET"
        var path: String
        var query: [URLQueryItem] = []
        var body: ShelfmarkJSON?
        var authenticated = true
        var timeout: TimeInterval?
    }

    /// Builds the `URLRequest` (internal for tests).
    nonisolated func urlRequest(_ request: Request) -> URLRequest {
        var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = (components.percentEncodedPath) + request.path
        if !request.query.isEmpty { components.queryItems = request.query }
        var urlRequest = URLRequest(url: components.url!, timeoutInterval: request.timeout ?? configuration.timeout)
        urlRequest.httpMethod = request.method
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = request.body {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try? JSONEncoder().encode(body)
        }
        applyHeaders(to: &urlRequest, authenticated: request.authenticated)
        return urlRequest
    }

    private nonisolated func applyHeaders(to request: inout URLRequest, authenticated: Bool) {
        request.setValue(configuration.userAgent, forHTTPHeaderField: "User-Agent")
        let reserved: Set<String> = ["authorization", "x-api-key", "cookie", "content-type", "host", "content-length"]
        for (name, value) in configuration.customHeaders where !reserved.contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if authenticated, case .apiKey(let key, let header) = configuration.auth {
            switch header {
            case .bearer: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            case .xApiKey: request.setValue(key, forHTTPHeaderField: "X-Api-Key")
            }
        }
    }

    private func decode<T: ShelfmarkJSONDecodable>(_ type: T.Type, _ request: Request) async throws -> T {
        let response = try await checked(request)
        return try ShelfmarkJSONReading.object(type, from: response.body)
    }

    private func decodeList<T: ShelfmarkJSONDecodable>(_ type: T.Type, _ request: Request) async throws -> [T] {
        let response = try await checked(request)
        return try ShelfmarkJSONReading.list(type, from: response.body)
    }

    /// Sends and maps any non-2xx to a `ShelfmarkError`.
    private func checked(_ request: Request) async throws -> ShelfmarkHTTPResponse {
        if request.authenticated, case .password = configuration.auth, !signedIn {
            try await signIn()
        }
        let response = try await perform(urlRequest(request), retryAuth: request.authenticated)
        guard (200..<300).contains(response.statusCode) else { throw Self.error(for: response) }
        return response
    }

    private func send(_ request: Request) async throws -> ShelfmarkHTTPResponse {
        try await perform(urlRequest(request), retryAuth: false)
    }

    /// One send; on a 401 under password auth, signs in once and replays.
    private func perform(_ request: URLRequest, retryAuth: Bool) async throws -> ShelfmarkHTTPResponse {
        let response = try await transmit(request)
        if response.statusCode == 401, retryAuth, case .password = configuration.auth {
            signedIn = false
            try await signIn()
            return try await transmit(request)
        }
        return response
    }

    private func transmit(_ request: URLRequest) async throws -> ShelfmarkHTTPResponse {
        do {
            return try await transport.send(request)
        } catch let error as ShelfmarkError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            if error.code == .timedOut { throw ShelfmarkError.timedOut }
            throw ShelfmarkError.network(error.localizedDescription)
        } catch {
            throw ShelfmarkError.network(error.localizedDescription)
        }
    }

    static func error(for response: ShelfmarkHTTPResponse) -> ShelfmarkError {
        let server = ShelfmarkServerError.parse(status: response.statusCode, body: response.body)
        switch response.statusCode {
        case 401:
            return .unauthorized
        case 403:
            if server.message == "Admin access required" { return .adminRequired }
            if let code = server.code, code.hasPrefix("policy_") { return .policy(server) }
            return .server(server)
        case 400 where server.code?.hasPrefix("policy_") == true:
            return .policy(server)
        default:
            return .server(server)
        }
    }

    static func segment(_ text: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
#endif
