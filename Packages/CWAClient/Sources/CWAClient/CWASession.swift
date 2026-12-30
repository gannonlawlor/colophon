import Foundation
import os

/// Owns the authenticated conversation with one CWA server: cookies (through the transport),
/// the CSRF token, form login and logout, session-expiry detection with one silent
/// re-login, and the local login rate-limit guard.
///
/// Every route wrapper in `CWAClient` goes through `send(_:)`. Phase 3 write routes only need
/// to build an `HTTPRequest` with a form, JSON or multipart body; CSRF and re-login are handled here.
public actor CWASession {
    /// Which of the profile's addresses requests go to now (one address unless the profile has several).
    public nonisolated let endpoint: ServerEndpoint
    /// The active address's configuration. Read once per request: a switch mid-flight does not
    /// mix two addresses in one exchange.
    public nonisolated var configuration: ServerConfiguration { endpoint.configuration }
    private let transport: any HTTPTransport
    private nonisolated var builder: RequestBuilder { RequestBuilder(configuration: configuration) }
    /// The endpoint generation the CSRF token belongs to (a token is only valid on its own host's session).
    private var csrfEndpointGeneration = 0
    private let credentialProvider: (any CredentialProvider)?
    private let rateLimiter: LoginRateLimiter
    /// How HTTP Basic routes (OPDS, `/ajax/book`) authenticate for this profile.
    public nonisolated let basicPolicy: BasicAuthPolicy
    /// What this server offers (`ServerCapabilities`), shared by every client of the session.
    public nonisolated let capabilityBox = ServerCapabilityBox()
    /// Books read through a CWA 5 server's API (`APIBookCache`).
    nonisolated let apiBooks = APIBookCache()
    nonisolated let apiWrites = APIWriteGate()

    /// Whether HTTP Basic routes can be used at the active address. Not with a web-page profile
    /// (no password), and not at an address whose own headers carry an `Authorization` header:
    /// that is a gateway's or proxy's password (HTTP Basic at a reverse proxy, or Authelia's
    /// header sign-in). CWA's credentials in its place would be refused by the proxy, and CWA
    /// checks the gateway's credentials against its own accounts on these routes, even when its
    /// reverse-proxy header login has signed the request in (verified live against Caddy
    /// `basic_auth` and Authelia in front of CWA 4.0.8). The sync then reads the HTML pages.
    public nonisolated var basicRoutesUsable: Bool {
        basicPolicy != .unavailable && !configuration.carriesOwnAuthorization
    }

    /// How HTTP Basic routes authenticate. They do not accept the session cookie.
    public enum BasicAuthPolicy: Sendable, Equatable {
        /// With the stored username and password (password sign-in).
        case credentials
        /// Without an `Authorization` header: the profile's headers sign every request in
        /// (CWA's reverse-proxy header login also covers Basic routes).
        case headers
        /// Not at all: a browser sign-in has no password. Callers use the HTML routes instead.
        case unavailable
    }
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "CWASession")

    private var csrfToken: String?
    private var loginTask: Task<Void, any Error>?
    /// Set when a silent re-login was refused for bad credentials; cleared by an explicit `login`.
    private var silentLoginBlocked = false
    /// Incremented on every successful login. A request that was sent before the latest login
    /// and came back logged out is simply retried instead of logging in again.
    private var loginGeneration = 0
    /// After a silent re-login was refused by a rate limit (local guard or server), every other
    /// request that finds the session gone fails fast until then instead of trying again. Many
    /// cover loads can hit an expired session at once; this keeps them to one login attempt.
    private var silentLoginRetryAfter: Date?
    /// Silent re-logins made by this session (tests and diagnostics; the persisted count is in
    /// the rate limiter's attempts).
    public private(set) var silentRelogins = 0

    /// - Parameters:
    ///   - credentialProvider: used for the one silent re-login after a session expires and for
    ///     HTTP Basic routes. Without it, an expired session surfaces as `unauthorized(.sessionExpired)`.
    ///   - rateLimiter: the login guard; share one per username across sessions (the app keeps one).
    public init(
        configuration: ServerConfiguration,
        transport: any HTTPTransport,
        credentialProvider: (any CredentialProvider)?,
        rateLimiter: LoginRateLimiter = LoginRateLimiter(),
        basicPolicy: BasicAuthPolicy = .credentials
    ) {
        self.init(endpoint: ServerEndpoint(configuration), transport: transport,
                  credentialProvider: credentialProvider, rateLimiter: rateLimiter, basicPolicy: basicPolicy)
    }

    /// A session whose address can change (a profile with several addresses). Cookies are kept
    /// per host by the transport, so a switch to an address without a session there ends in one
    /// silent login, exactly like a session that ended.
    public init(
        endpoint: ServerEndpoint,
        transport: any HTTPTransport,
        credentialProvider: (any CredentialProvider)?,
        rateLimiter: LoginRateLimiter = LoginRateLimiter(),
        basicPolicy: BasicAuthPolicy = .credentials
    ) {
        self.basicPolicy = basicPolicy
        self.endpoint = endpoint
        self.transport = transport
        self.credentialProvider = credentialProvider
        self.rateLimiter = rateLimiter
    }

    // MARK: - Sending

    /// Sends a request, renewing the session once and the CSRF token once when needed.
    /// Throws `CWAError` (or `CancellationError`).
    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await perform(request, mayRelogin: true, mayRefreshCSRF: true)
    }

    private func perform(_ request: HTTPRequest, mayRelogin: Bool, mayRefreshCSRF: Bool) async throws -> HTTPResponse {
        try Task.checkCancellation()
        let token = request.attachesCSRF ? try await currentCSRFToken() : nil
        let configuration = self.configuration
        let builder = RequestBuilder(configuration: configuration)
        var basic: Credentials?
        // A gateway's or proxy's own Authorization header cannot go to CWA's Basic routes, nor be
        // replaced by CWA's credentials (see `basicRoutesUsable`).
        if request.auth == .basic, configuration.carriesOwnAuthorization { throw CWAError.unauthorized(.noCredentials) }
        if request.auth == .basic {
            switch basicPolicy {
            case .credentials:
                basic = await credentialProvider?.credentials()
                if basic == nil { throw CWAError.unauthorized(.noCredentials) }
            case .headers:
                basic = nil
            case .unavailable:
                throw CWAError.unauthorized(.noCredentials)
            }
        }
        let urlRequest = builder.urlRequest(for: request, csrfToken: token, basic: basic)
        let generation = loginGeneration
        let response = try await transmit(urlRequest)

        switch ResponseClassifier.classify(response, for: request, configuration: configuration) {
        case .success:
            return response
        case .failure(let error):
            throw error
        case .csrfRejected:
            guard mayRefreshCSRF else {
                throw CWAError.server(status: 400, message: ResponseClassifier.errorMessage(response))
            }
            logger.info("CSRF token rejected on \(LogSafe.route(request.path), privacy: .public); refreshing once")
            csrfToken = nil
            _ = try await currentCSRFToken()
            // Reading the new token found the session gone and signed in again: the write met an
            // ended session, so it is not replayed either.
            if loginGeneration != generation, !request.replaysAfterRelogin { throw CWAError.sessionRenewed }
            return try await perform(request, mayRelogin: mayRelogin, mayRefreshCSRF: false)
        case .loggedOut:
            guard mayRelogin else { throw CWAError.unauthorized(.sessionExpired) }
            if generation == loginGeneration {
                logger.info("Session lost on \(LogSafe.route(request.path), privacy: .public); trying one silent login")
                try await silentRelogin()
            }
            // Reads are sent again once. A write was refused by the sign-in check, so it did not
            // happen; it is never replayed (the caller re-reads and decides).
            guard request.replaysAfterRelogin else { throw CWAError.sessionRenewed }
            return try await perform(request, mayRelogin: false, mayRefreshCSRF: mayRefreshCSRF)
        }
    }

    /// Sends a request that carries no session (`.anonymous`: no cookies, no CSRF, no Basic) and
    /// returns the answer as it came, without the session's interpretation. For the Kobo routes,
    /// whose gateway answers need their own reading (`CWAClient.sendKobo`).
    public func sendWithoutSession(_ request: HTTPRequest) async throws -> HTTPResponse {
        precondition(request.auth == .anonymous && !request.attachesCSRF, "only for requests without a session")
        try Task.checkCancellation()
        return try await transmit(builder.urlRequest(for: request))
    }

    // MARK: - Downloads

    /// A file streamed from the server.
    public struct DownloadedFile: Sendable {
        /// Status and headers (the body is in `fileURL`).
        public var response: HTTPResponse
        /// A temporary file the caller owns: move it or delete it.
        public var fileURL: URL
        /// The file name from `Content-Disposition`, when the server sent one.
        public var suggestedFilename: String? {
            response.header("content-disposition").flatMap(ContentDisposition.filename)
        }
    }

    /// Streams a GET route to a temporary file with progress (book downloads), with the same
    /// session renewal as `send(_:)`. Throws `CWAError` (or `CancellationError`).
    public func download(_ request: HTTPRequest, progress: @escaping DownloadProgressHandler) async throws -> DownloadedFile {
        try await performDownload(request, progress: progress, mayRelogin: true)
    }

    private func performDownload(_ request: HTTPRequest, progress: @escaping DownloadProgressHandler, mayRelogin: Bool) async throws -> DownloadedFile {
        try Task.checkCancellation()
        let configuration = self.configuration
        let urlRequest = RequestBuilder(configuration: configuration).urlRequest(for: request)
        let generation = loginGeneration
        let (head, file): (HTTPResponse, URL)
        do {
            (head, file) = try await transport.download(urlRequest, progress: progress)
        } catch {
            throw CWAError.wrap(error)
        }
        // Classify with a peek at the body so error pages and login pages are recognised.
        var peek = head
        if !(200...299).contains(head.statusCode) || head.contentType.hasPrefix("text/html") {
            peek.body = (try? FileHandle(forReadingFrom: file)).map { handle in
                defer { try? handle.close() }
                return (try? handle.read(upToCount: 64 * 1024)) ?? Data()
            } ?? Data()
        }
        var outcome = ResponseClassifier.classify(peek, for: request, configuration: configuration)
        if outcome == .success, head.contentType.hasPrefix("text/html"), ResponseClassifier.looksLikeLoginPage(peek) {
            outcome = .loggedOut
        }
        if outcome == .success {
            return DownloadedFile(response: head, fileURL: file)
        }
        try? FileManager.default.removeItem(at: file)
        switch outcome {
        case .failure(let error):
            throw error
        case .csrfRejected:
            throw CWAError.server(status: 400, message: ResponseClassifier.errorMessage(peek))
        case .success, .loggedOut:
            guard mayRelogin else { throw CWAError.unauthorized(.sessionExpired) }
            if generation == loginGeneration {
                logger.info("Session lost on download \(LogSafe.route(request.path), privacy: .public); trying one silent login")
                try await silentRelogin()
            }
            return try await performDownload(request, progress: progress, mayRelogin: false)
        }
    }

    private func transmit(_ request: URLRequest) async throws -> HTTPResponse {
        do {
            return try await transport.send(request)
        } catch {
            throw CWAError.wrap(error)
        }
    }

    // MARK: - CSRF

    /// The CSRF token for this session, read from `/me` on first use (API_NOTES §3).
    public func currentCSRFToken() async throws -> String {
        if csrfEndpointGeneration != endpoint.generation {
            csrfToken = nil
            csrfEndpointGeneration = endpoint.generation
        }
        if let csrfToken { return csrfToken }
        if !capabilityBox.usesJSONAPI {
            do {
                let response = try await perform(
                    HTTPRequest(path: "/me", expects: .html), mayRelogin: true, mayRefreshCSRF: false
                )
                if let token = try HTMLPageParser().parse(response.bodyText).csrfToken {
                    csrfToken = token
                    return token
                }
            } catch CWAError.server(status: 404, message: _) {}
            // CWA 5 sends /me to its web app: the server was updated since its version was read.
            guard await identify()?.usesJSONAPI == true else {
                throw CWAError.unsupportedServer("no csrf_token on /me")
            }
        }
        // The API gives a token to anyone, so check the session first (signing in again if it ended).
        _ = try await apiAccount()
        let response = try await perform(HTTPRequest(path: Self.apiCSRFPath), mayRelogin: true, mayRefreshCSRF: false)
        let token = try Self.apiCSRFToken(response)
        csrfToken = token
        return token
    }

    // MARK: - CWA 5 (JSON API)

    static let apiCSRFPath = "/api/v1/auth/csrf"

    private static func apiCSRFToken(_ response: HTTPResponse) throws -> String {
        guard let token = try JSONObject.decode(response.body, context: "auth/csrf").string("csrf_token"), !token.isEmpty else {
            throw CWAError.unsupportedServer("no csrf_token from \(apiCSRFPath)")
        }
        return token
    }

    /// Reads the version again. `nil` when the server does not say.
    private func identify() async -> ServerVersion? {
        let request = HTTPRequest(path: "/health", auth: .anonymous, expects: .json)
        guard let response = try? await transmit(builder.urlRequest(for: request)),
              let raw = try? HealthParser().parse(response.body), let version = ServerVersion(raw) else { return nil }
        capabilityBox.version = version
        return version
    }

    /// The signed-in account (`GET /api/v1/auth/me`, raw JSON).
    ///
    /// With anonymous browsing on, the API does not refuse a request whose session has ended: it
    /// answers as the guest, with the guest's books. The sync would take those for the account's
    /// library, so a guest's answer counts as an ended session here.
    func apiAccount() async throws -> Data {
        let request = HTTPRequest(path: "/api/v1/auth/me")
        let generation = loginGeneration
        let response = try await perform(request, mayRelogin: true, mayRefreshCSRF: false)
        guard try JSONObject.decode(response.body, context: "auth/me").bool("anonymous") == true else { return response.body }
        if generation == loginGeneration { try await silentRelogin() }
        let second = try await perform(request, mayRelogin: false, mayRefreshCSRF: false)
        guard try JSONObject.decode(second.body, context: "auth/me").bool("anonymous") != true else {
            throw CWAError.unauthorized(.sessionExpired)
        }
        return second.body
    }

    /// `POST /api/v1/auth/login`. The caller has cleared the cookies: a session that is still
    /// signed in is answered with success whatever the password.
    private func performAPILogin(_ credentials: Credentials, kind: LoginAttempt.Kind, csrf: HTTPResponse) async throws {
        let token = try Self.apiCSRFToken(csrf)
        if configuration.baseURL.scheme?.lowercased() == "http", Self.setsSecureSessionCookie(csrf) {
            throw CWAError.rejected(Self.secureCookieOverHTTPMessage)
        }
        try await rateLimiter.acquire(for: credentials.username, kind: kind)
        let body = try JSONSerialization.data(withJSONObject: [
            "username": credentials.username, "password": credentials.password, "remember": true,
        ] as [String: Any])
        let post = HTTPRequest(method: .post, path: "/api/v1/auth/login", body: .json(body), auth: .none,
                               headers: ["X-CSRFToken": token], attachesCSRF: false)
        let response = try await transmit(builder.urlRequest(for: post))
        switch response.statusCode {
        case 200:
            guard try JSONObject.decode(response.body, context: "auth/login").int("id") != nil else {
                throw CWAError.unsupportedServer("login answered without an account")
            }
        case 401:
            throw CWAError.unauthorized(.invalidCredentials)
        case 403:
            throw CWAError.rejected(ResponseClassifier.errorMessage(response) ?? "The server refused this sign-in.")
        case 429:
            let until = ResponseClassifier.retryAfter(response) ?? Date().addingTimeInterval(60)
            await rateLimiter.noteServerRateLimit(for: credentials.username, until: until)
            throw CWAError.rateLimited(retryAfter: until)
        default:
            throw CWAError.server(status: response.statusCode, message: ResponseClassifier.errorMessage(response))
        }
    }

    /// The API's CSRF answer when this server is to be signed in to through the API.
    private func apiLoginStart() async throws -> HTTPResponse? {
        let response = try await transmit(builder.urlRequest(for: HTTPRequest(path: Self.apiCSRFPath, auth: .none)))
        return response.statusCode == 200 && ResponseClassifier.looksLikeJSON(response.body) ? response : nil
    }

    private func finishLogin(kind: LoginAttempt.Kind) {
        loginGeneration += 1
        if kind == .silent { silentRelogins += 1 }
        logger.info("Logged in (\(kind.rawValue, privacy: .public))")
    }

    /// A token read now, for a request sent outside the session (a background upload), which
    /// cannot refresh a stale token itself. Also checks the session, logging in again if needed.
    public func freshCSRFToken() async throws -> String {
        csrfToken = nil
        return try await currentCSRFToken()
    }

    // MARK: - Login and logout

    /// Logs in with explicit credentials (connection screen). Consumes one login from the
    /// rate-limit budget. Clears any previous session first.
    public func login(_ credentials: Credentials) async throws {
        silentLoginBlocked = false
        silentLoginRetryAfter = nil
        try await runLogin(kind: .explicit) { credentials }
    }

    /// Ends the session on the server (best effort) and drops all cookies and the CSRF token.
    public func logout() async {
        _ = try? await transport.send(builder.urlRequest(for: HTTPRequest(path: "/logout", expects: .any)))
        await transport.clearCookies()
        csrfToken = nil
    }

    private func silentRelogin() async throws {
        if let loginTask {
            // Another request is already logging in; share its outcome.
            try await loginTask.value
            return
        }
        guard !silentLoginBlocked, let provider = credentialProvider else {
            throw CWAError.unauthorized(.sessionExpired)
        }
        if let until = silentLoginRetryAfter {
            if until > Date() { throw CWAError.rateLimited(retryAfter: until) }
            silentLoginRetryAfter = nil
        }
        do {
            try await runLogin(kind: .silent) {
                guard let credentials = await provider.credentials() else {
                    throw CWAError.unauthorized(.noCredentials)
                }
                return credentials
            }
        } catch CWAError.unauthorized(.invalidCredentials) {
            silentLoginBlocked = true
            throw CWAError.unauthorized(.invalidCredentials)
        } catch CWAError.rateLimited(let retryAfter) {
            silentLoginRetryAfter = retryAfter ?? Date().addingTimeInterval(60)
            throw CWAError.rateLimited(retryAfter: silentLoginRetryAfter)
        }
    }

    /// Runs one login as a shared task so concurrent callers never trigger a second attempt.
    private func runLogin(kind: LoginAttempt.Kind, _ credentials: @escaping @Sendable () async throws -> Credentials) async throws {
        if let loginTask {
            try await loginTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { throw CancellationError() }
            try await self.performLogin(credentials(), kind: kind)
        }
        loginTask = task
        defer { loginTask = nil }
        try await task.value
    }

    private func performLogin(_ credentials: Credentials, kind: LoginAttempt.Kind) async throws {
        await transport.clearCookies(forHost: configuration.baseURL.host() ?? "")
        csrfToken = nil
        let builder = RequestBuilder(configuration: configuration)
        if capabilityBox.usesJSONAPI, let start = try await apiLoginStart() {
            try await performAPILogin(credentials, kind: kind, csrf: start)
            finishLogin(kind: kind)
            return
        }

        // 1. Login page: fresh session cookie and the CSRF token for the form.
        let pageRequest = HTTPRequest(path: "/login", auth: .none, expects: .html)
        let page = try await transmit(builder.urlRequest(for: pageRequest))
        guard page.statusCode == 200 else {
            throw CWAError.server(status: page.statusCode, message: ResponseClassifier.errorMessage(page))
        }
        guard let formToken = try HTMLPageParser().parse(page.bodyText).csrfToken else {
            // CWA 5's web app has no form in its page: sign in through its API.
            if await identify()?.usesJSONAPI == true, let start = try await apiLoginStart() {
                try await performAPILogin(credentials, kind: kind, csrf: start)
                finishLogin(kind: kind)
                return
            }
            throw CWAError.unsupportedServer("no csrf_token on the login page")
        }
        // CWA 4.x marks its session cookie Secure when OAuth/OIDC login or "Use via HTTPS" is on
        // (cps/__init__.py): over plain HTTP no client sends it back, so the form post would fail
        // with "CSRF session token is missing" (400). Say what is wrong instead, before posting.
        if configuration.baseURL.scheme?.lowercased() == "http", Self.setsSecureSessionCookie(page) {
            throw CWAError.rejected(Self.secureCookieOverHTTPMessage)
        }

        // 2. Count the attempt locally before it is sent.
        try await rateLimiter.acquire(for: credentials.username, kind: kind)

        // 3. Post the form.
        let post = HTTPRequest(
            method: .post, path: "/login",
            body: .form([
                FormField("next", "/"),
                FormField("csrf_token", formToken),
                FormField("username", credentials.username),
                FormField("password", credentials.password),
                FormField("remember_me", "on"),
            ]),
            auth: .none, expects: .html, attachesCSRF: false
        )
        let response = try await transmit(builder.urlRequest(for: post))
        try await interpretLoginResponse(response, username: credentials.username)
        finishLogin(kind: kind)
    }

    static let secureCookieOverHTTPMessage = "This server keeps its sign-in only over HTTPS: CWA marks the session cookie as secure when its OAuth / OpenID Connect login or “Use via HTTPS” is on, so nothing can stay signed in at this plain-HTTP address. Use the server’s https:// address."

    /// Whether the answer sets CWA's `session` cookie with the `Secure` attribute.
    static func setsSecureSessionCookie(_ response: HTTPResponse) -> Bool {
        guard let header = response.header("set-cookie") else { return false }
        return header.components(separatedBy: ", session=").enumerated().contains { index, part in
            let cookie = index == 0 ? part : "session=" + part
            let attributes = cookie.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            return attributes.first?.hasPrefix("session=") == true && attributes.contains("secure")
        }
    }

    private func interpretLoginResponse(_ response: HTTPResponse, username: String) async throws {
        if response.isRedirect {
            if ResponseClassifier.isLoginRedirect(response, configuration: configuration) {
                throw CWAError.unauthorized(.invalidCredentials)
            }
            return
        }
        switch response.statusCode {
        case 200:
            let page = try HTMLPageParser().parse(response.bodyText)
            let messages = page.flashMessages
            if Self.isRateLimitAnswer(response, flashes: messages) {
                let until = ResponseClassifier.retryAfter(response) ?? Date().addingTimeInterval(60)
                await rateLimiter.noteServerRateLimit(for: username, until: until)
                throw CWAError.rateLimited(retryAfter: until)
            }
            if page.isLoginPage || messages.contains(where: { $0.category == .danger }) {
                throw CWAError.unauthorized(.invalidCredentials)
            }
            throw CWAError.unsupportedServer("login answered 200 without a redirect")
        case 429:
            let until = ResponseClassifier.retryAfter(response) ?? Date().addingTimeInterval(60)
            await rateLimiter.noteServerRateLimit(for: username, until: until)
            throw CWAError.rateLimited(retryAfter: until)
        default:
            throw CWAError.server(status: response.statusCode, message: ResponseClassifier.errorMessage(response))
        }
    }

    /// Whether a 200 answer to `POST /login` means "rate limited". CWA words the refusal in the
    /// visitor's language (a logged-out page follows `Accept-Language`: "Please wait one minute…",
    /// "Bitte eine Minute … warten"), so the client reads the limiter's headers instead, which
    /// flask-limiter adds to every answer of the login route: `X-RateLimit-Remaining: 0` means the
    /// server refuses the next attempt, whatever this one was. A wrong password on the last allowed
    /// attempt therefore also reads as "rate limited": harmless, the user waits a minute and the
    /// next answer tells. Only when a proxy stripped those headers does the English word still count.
    static func isRateLimitAnswer(_ response: HTTPResponse, flashes: [FlashMessage]) -> Bool {
        if let remaining = response.header("x-ratelimit-remaining") {
            return Int(remaining.trimmingCharacters(in: .whitespaces)) == 0
        }
        return flashes.contains { $0.text.localizedCaseInsensitiveContains("wait") }
    }

    /// What is left of the login budget for the stored username, or nil without stored credentials.
    public func loginBudget() async -> LoginBudget? {
        guard let username = await credentialProvider?.credentials()?.username else { return nil }
        return await rateLimiter.budget(for: username)
    }

    /// Stores cookies a browser sign-in obtained (the CWA session and any gateway's), so every
    /// request, cover, download and upload carries them. Drops the CSRF token of the old session.
    public func adoptCookies(_ cookies: [HTTPCookie]) async {
        await transport.addCookies(cookies)
        csrfToken = nil
        loginGeneration += 1
    }

    // MARK: - Helpers for callers outside the client

    /// A `URLRequest` for an arbitrary server URL (cover images, downloads) carrying the fixed
    /// User-Agent and custom headers, with cookies from the session's storage.
    public nonisolated func authorizedRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = true
        builder.applyCommonHeaders(to: &request)
        return request
    }
}
