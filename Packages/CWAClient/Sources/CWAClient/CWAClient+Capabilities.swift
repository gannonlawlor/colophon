import Foundation

/// Read-only probes that learn what a server offers (`ServerCapabilities`).
///
/// Rules the probes keep (verified live against CWA 4.0.8, API_NOTES §14):
/// - No `POST`, ever. Write routes are detected with `OPTIONS`: Flask answers it for every route
///   itself, without running the view, the login check or CSRF, and its `Allow` header lists the
///   methods of every rule that matches the path. A route that takes `POST` lists it.
///   A `GET` cannot tell: Calibre-Web's catch-all `/<data>/<sort_param>/<book_id>` route answers
///   any GET of two to four path segments with the library page (200), so a POST-only route and a
///   missing one look the same.
/// - Read routes are asked with `GET`. A missing two-segment route answers 308 to the same path
///   with a trailing slash (the catch-all's `/<data>/<sort_param>/` variant): that is an observed
///   absence. A body of the wrong kind (the library page where JSON or a feed was expected) is not
///   a decision either way.
/// - The session is reused; probes never log in themselves. They run right after a sign-in or a
///   server-info read, when the session is fresh (an expired session renews through the session's
///   usual single silent re-login, like any other read).
/// - A probe that cannot tell (network error, unexpected status or body) leaves the capability
///   `nil` and marks the set incomplete, so it is asked again later; `nil` keeps the verified
///   behaviour.
extension CWAClient {
    /// The capabilities this client currently goes by (`ServerCapabilities.unknown` until set).
    public var capabilities: ServerCapabilities {
        get { session.capabilityBox.value }
        nonmutating set { session.capabilityBox.value = newValue }
    }

    /// Probes the server once. Never throws for an individual probe (cancellation aside).
    /// - Parameters:
    ///   - version: the version `/health` reported (stored with the result).
    ///   - permissions: the account's roles (admin routes are probed for admins only; the upload
    ///     capability is the upload role).
    ///   - sampleBookUUID: a book the account can see, for the `/ajax/book` probe.
    public func probeCapabilities(version: ServerVersion, permissions: AccountPermissions,
                                  sampleBookUUID: String?, now: Date = Date()) async throws -> ServerCapabilities {
        if version.usesJSONAPI { return try await apiCapabilities(version: version, permissions: permissions, now: now) }
        var complete = true
        func record(_ outcome: ProbeOutcome) -> Bool? {
            switch outcome {
            case .present: return true
            case .absent: return false
            case .unknown:
                complete = false
                return nil
            }
        }
        var result = ServerCapabilities(serverVersion: version.raw, probedAt: now)
        result.singleFieldEdits = record(try await probePostRoute("/ajax/editbooks/title"))
        result.toggleRoutes = record(try await probePostRoute("/ajax/toggleread/0"))
        if supportsFeeds {
            result.opdsFeeds = record(try await probeRead(HTTPRequest(path: "/opds", auth: .basic, expects: .xml)))
            result.magicShelves = record(try await probeRead(HTTPRequest(path: "/opds/magicshelfindex", auth: .basic, expects: .xml)))
            if let sampleBookUUID {
                let encoded = sampleBookUUID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sampleBookUUID
                result.bookDetailsRoute = record(try await probeRead(HTTPRequest(path: "/ajax/book/\(encoded)", auth: .basic, expects: .json)))
            }
        }
        result.koboSync = record(try await probeKobo())
        if permissions.isAdmin {
            result.cwaAdminRoutes = record(try await probeRead(HTTPRequest(path: "/duplicates/status", expects: .json)))
        }
        result.metadataProviders = record(try await probeProviders())
        result.uploads = permissions.canUpload
        result.isComplete = complete
        return result
    }

    enum ProbeOutcome: Equatable {
        case present, absent, unknown
    }

    /// A POST-only route asked with `OPTIONS`: an `Allow` header naming POST means it exists, one
    /// without POST (only the catch-all GET route matched) or a 404 that it does not.
    func probePostRoute(_ path: String) async throws -> ProbeOutcome {
        do {
            let response = try await session.send(HTTPRequest(method: .options, path: path, expects: .any, replaysAfterRelogin: true))
            return Self.outcome(ofOptions: response)
        } catch let error as CWAError {
            if case .server(let status, _) = error, status == 404 { return .absent }
            return .unknown // 405 (OPTIONS refused, e.g. by a proxy), 501, network errors
        }
    }

    static func outcome(ofOptions response: HTTPResponse) -> ProbeOutcome {
        guard (200...299).contains(response.statusCode), let allow = response.header("allow") else { return .unknown }
        let methods = allow.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        return methods.contains("POST") ? .present : .absent
    }

    /// A read route: an answer of the expected kind means it exists; 404, or a redirect to the
    /// same path with a trailing slash (no route has exactly this path), that it does not.
    func probeRead(_ request: HTTPRequest) async throws -> ProbeOutcome {
        try await probeReadResponse(request).outcome
    }

    /// The same, returning the response when the route answered as expected.
    func probeReadResponse(_ request: HTTPRequest) async throws -> (outcome: ProbeOutcome, response: HTTPResponse?) {
        var raw = request
        raw.expects = .any
        raw.headers["Accept"] = RequestBuilder.accept(for: request.expects)
        do {
            let response = try await session.send(raw)
            let outcome = Self.outcome(ofRead: response, path: request.path, expecting: request.expects)
            return (outcome, outcome == .present ? response : nil)
        } catch let error as CWAError {
            // A header sign-in refused on the Basic routes only (NextGen's default): not usable.
            if case .unauthorized = error, request.auth == .basic, session.basicPolicy == .headers { return (.absent, nil) }
            return (Self.outcome(of: error), nil)
        }
    }

    static func outcome(ofRead response: HTTPResponse, path: String, expecting: HTTPRequest.Expectation) -> ProbeOutcome {
        if response.isRedirect {
            guard let location = response.header("location") else { return .unknown }
            // `URLComponents` keeps the trailing slash (`URL.path` drops it). The suffix test allows
            // a path prefix (a server below `/books`).
            guard let targetPath = URLComponents(string: location)?.path else { return .unknown }
            return targetPath.hasSuffix(path + "/") ? .absent : .unknown
        }
        guard (200...299).contains(response.statusCode) else { return .unknown }
        switch expecting {
        case .json:
            return ResponseClassifier.looksLikeJSON(response.body) ? .present : .unknown
        case .xml:
            let head = String(decoding: response.body.prefix(512), as: UTF8.self)
            return head.contains("<?xml") || head.contains("<feed") ? .present : .unknown
        case .html, .any:
            return .present
        }
    }

    private func probeKobo() async throws -> ProbeOutcome {
        do {
            let me = try await session.send(HTTPRequest(path: "/me", expects: .html))
            return KoboToken.tokenPagePath(inProfilePage: me.bodyText) == nil ? .absent : .present
        } catch is CWAError {
            return .unknown
        }
    }

    private func probeProviders() async throws -> ProbeOutcome {
        let (outcome, response) = try await probeReadResponse(HTTPRequest(path: "/metadata/provider", expects: .json))
        guard outcome == .present, let response else { return outcome }
        guard let providers = try? MetadataProviderParser().parse(response.body) else { return .unknown }
        return providers.contains(where: \.isSearchable) ? .present : .absent
    }

    static func outcome(of error: CWAError) -> ProbeOutcome {
        switch error {
        case .server(let status, _) where status == 405: .present
        case .server(let status, _) where status == 404 || status == 501: .absent
        case .forbidden: .present // the route exists; this account may not use it
        default: .unknown
        }
    }
}
