import Foundation

/// Read-only probes that learn what a server offers (`ServerCapabilities`).
///
/// Rules the probes keep:
/// - Only `GET` requests. Write routes are detected by asking them with `GET`: Flask answers a
///   route that exists but only takes `POST` with 405 before any view code runs (and before the
///   login check), and a route that does not exist with 404. Nothing is changed on the server.
/// - The session is reused; probes never log in themselves. They run right after a sign-in or a
///   server-info read, when the session is fresh (an expired session renews through the session's
///   usual single silent re-login, like any other read).
/// - A probe that cannot tell (network error, unexpected status) leaves the capability `nil`
///   and marks the set incomplete, so it is asked again later; `nil` keeps the verified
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

    /// A POST-only route asked with GET: 405 means it exists, 404 that it does not.
    func probePostRoute(_ path: String) async throws -> ProbeOutcome {
        do {
            _ = try await session.send(HTTPRequest(path: path, expects: .any))
            return .present // a GET handler (a later server) still means the route is there
        } catch let error as CWAError {
            return Self.outcome(of: error)
        }
    }

    /// A read route: an answer means it exists, 404 that it does not.
    func probeRead(_ request: HTTPRequest) async throws -> ProbeOutcome {
        do {
            _ = try await session.send(request)
            return .present
        } catch let error as CWAError {
            return Self.outcome(of: error)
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
        do {
            return try await metadataProviders().contains(where: \.isSearchable) ? .present : .absent
        } catch let error as CWAError {
            return Self.outcome(of: error)
        }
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
