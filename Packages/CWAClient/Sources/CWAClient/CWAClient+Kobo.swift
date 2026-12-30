import Foundation

/// Why a Kobo reading-state request could not be used.
public enum KoboSyncError: Error, Sendable, Equatable {
    /// The server refused the token (it was deleted or regenerated on the server).
    case invalidToken
    /// The server's Kobo sync is off (no "Create/View" link on `/me`, or no Kobo routes).
    case syncDisabled
    /// The server does not know the book (it hands such requests on to the Kobo store).
    case bookNotFound
    /// A sign-in gateway in front of the server stopped the request (`/kobo/` is not let through
    /// without the gateway's sign-in). Its sign-in host, for the message.
    case blockedByGateway(String)
    /// The token page would change the library: CWA before 4.0.7 (and 3.x) queues an EPUB → KEPUB
    /// conversion of every book without a KEPUB whenever the "Create/View" page is opened
    /// (`kobo_auth.py`, docs/COMPATIBILITY.md). The token must be pasted instead.
    case tokenPageChangesLibrary(ServerVersion)

    /// What to tell the user when a gateway stops Kobo requests.
    public static func gatewayMessage(_ host: String) -> String {
        "A sign-in gateway in front of the server (\(host)) stops Kobo requests, so reading positions stay on this device. Let paths starting with /kobo/ through the gateway without its sign-in: a Kobo e-reader needs the same, and the token in the path still protects them."
    }
}

extension KoboSyncError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidToken: "The server refused the Kobo token."
        case .syncDisabled: "Kobo sync is off on the server."
        case .bookNotFound: "The server does not know this book."
        case .blockedByGateway(let host): Self.gatewayMessage(host)
        case .tokenPageChangesLibrary(let version):
            "On \(version.displayName) the server converts every book in the library for Kobo when its token page is opened, so Colophon does not open it. Paste the token from the web interface (Profile → Kobo Sync Token) in Settings → Kobo Sync."
        }
    }
}

/// CWA's Kobo reading-state API (API_NOTES §8.3), used to keep Colophon's reading position and
/// the user's Kobo in step.
///
/// Rules this extension keeps:
/// - It never calls `/kobo/<token>/v1/library/sync`: CWA tracks synced books per user, so a sync
///   from Colophon would advance the cursor and the user's Kobo would skip new books.
/// - Kobo routes are sent without cookies (`.anonymous`): `@requires_kobo_auth` signs the token's
///   owner in and sets a cookie, which must not replace the app's own session.
/// - `GET …/state` creates an empty state row on the server, so callers read one book at a
///   time (when it is opened), never the whole library.
/// - Token retrieval only reads the existing token ("Create/View"); it never deletes or
///   regenerates one, which would disconnect the user's Kobo.
extension CWAClient {
    /// The user's Kobo sync token from the profile page's "Create/View" link (session auth).
    /// CWA creates a token only when the user has none, and returns the existing one otherwise.
    /// Throws `KoboSyncError.syncDisabled` when the server's Kobo sync is off, and
    /// `tokenPageChangesLibrary` (before any page is read) on a version whose token page converts
    /// the whole library (`KoboToken.tokenPageIsReadOnly`).
    public func koboAuthToken() async throws -> String {
        let version = try await serverVersion()
        guard KoboToken.tokenPageIsReadOnly(on: version) else {
            throw KoboSyncError.tokenPageChangesLibrary(version)
        }
        if usesJSONAPI { return try await apiKoboAuthToken() }
        let me = try await session.send(HTTPRequest(path: "/me", expects: .html))
        guard let path = KoboToken.tokenPagePath(inProfilePage: me.bodyText) else {
            throw KoboSyncError.syncDisabled
        }
        let page = try await session.send(HTTPRequest(path: path, expects: .html))
        guard let token = KoboToken.fromTokenPage(page.bodyText) else {
            throw CWAError.decoding("no Kobo token on the token page")
        }
        return token
    }

    /// One book's reading state. `nil` when the server does not know the book (it then hands
    /// the request to the Kobo store, so the answer is not a CWA state).
    public func koboReadingState(token: String, bookUUID: String) async throws -> KoboReadingState? {
        guard let bookUUID = try await koboUUID(bookUUID) else { return nil }
        let response: HTTPResponse
        do {
            response = try await sendKobo(HTTPRequest(path: Self.koboStatePath(token: token, uuid: bookUUID),
                                                      auth: .anonymous, expects: .any))
        } catch KoboSyncError.bookNotFound {
            return nil
        }
        guard response.statusCode == 200, ResponseClassifier.looksLikeJSON(response.body) else { return nil }
        return try KoboStateParser.parse(response.body, uuid: bookUUID)
    }

    /// Stores a reading position on the server. The server stamps the time itself, so the
    /// user's Kobo receives it as a changed reading state at its next sync. `Finished` also marks
    /// the book read in CWA.
    public func updateKoboReadingState(token: String, update: KoboStateUpdate) async throws {
        guard let uuid = try await koboUUID(update.bookUUID) else { throw KoboSyncError.bookNotFound }
        var update = update
        update.bookUUID = uuid
        let request = HTTPRequest(
            method: .put, path: Self.koboStatePath(token: token, uuid: update.bookUUID),
            body: .json(try update.jsonBody()), auth: .anonymous, expects: .json,
            replaysAfterRelogin: false
        )
        let response = try await sendKobo(request)
        guard KoboStateParser.updateSucceeded(response.body) else {
            throw CWAError.rejected("The server did not store the reading position.")
        }
    }

    /// The uuid the Kobo routes know a book by: CWA 5's lists give the app a stand-in.
    private func koboUUID(_ uuid: String) async throws -> String? {
        RemoteBook.isPlaceholderUUID(uuid) ? try await apiUUID(ofPlaceholder: uuid) : uuid
    }

    static func koboStatePath(token: String, uuid: String) -> String {
        let safeUUID = uuid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? uuid
        return "/kobo/\(token)/v1/library/\(safeUUID)/state"
    }

    private func sendKobo(_ request: HTTPRequest) async throws -> HTTPResponse {
        let response = try await session.sendWithoutSession(request)
        let configuration = session.configuration
        // A gateway's sign-in (a redirect to its portal, Authelia's 401 with one, oauth2-proxy's
        // 403 page) is not CWA refusing the token. CWA's own hand-off of an unknown book goes to
        // the Kobo store, which is not a gateway.
        if let gateway = GatewayDetection.signIn(response, configuration: configuration),
           !Self.isKoboStore(host: gateway.host) {
            throw KoboSyncError.blockedByGateway(gateway.displayName)
        }
        switch ResponseClassifier.classify(response, for: request, configuration: configuration) {
        case .success:
            return response
        case .failure(.unauthorized(let reason)):
            // 401: the token was refused. A redirect elsewhere (classified as "no credentials"
            // for a cookie-less request) is CWA passing an unknown book on to the Kobo store.
            throw reason == .noCredentials ? KoboSyncError.bookNotFound : KoboSyncError.invalidToken
        case .failure(.server(let status, _)) where status == 404:
            // The Kobo blueprint is only registered while Kobo sync is on.
            throw KoboSyncError.syncDisabled
        case .failure(let error):
            throw error
        case .loggedOut, .csrfRejected:
            // Not reachable for a request without a session; read as a refused token.
            throw KoboSyncError.invalidToken
        }
    }

    /// Hosts CWA hands Kobo requests on to (`storeapi.kobo.com` and the like).
    static func isKoboStore(host: String) -> Bool {
        let host = host.lowercased()
        return host == "kobo.com" || host.hasSuffix(".kobo.com") || host.hasSuffix(".kobobooks.com")
    }
}
