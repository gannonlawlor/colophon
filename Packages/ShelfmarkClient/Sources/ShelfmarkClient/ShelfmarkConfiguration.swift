#if SHELFMARK
import Foundation

/// How the client authenticates.
public enum ShelfmarkAuth: Sendable, Equatable {
    /// The server's `SHELFMARK_API_KEY`. Acts as the first admin user: full admin rights.
    case apiKey(String, header: APIKeyHeader = .bearer)
    /// Built-in (or CWA-database) username and password; the client keeps a session cookie
    /// and signs in again once when it expires.
    case password(username: String, password: String)
    /// No credentials (servers with `auth_mode: none`, or probing before sign-in).
    case none

    public enum APIKeyHeader: String, Sendable, Equatable, CaseIterable {
        /// `Authorization: Bearer <key>`
        case bearer
        /// `X-Api-Key: <key>`
        case xApiKey
    }

    var isAPIKey: Bool {
        if case .apiKey = self { return true }
        return false
    }
}

/// Everything needed to talk to one Shelfmark server.
public struct ShelfmarkConfiguration: Sendable, Equatable {
    /// The server root (no trailing slash), e.g. `https://shelfmark.example.com` or a sub-path
    /// under a reverse proxy.
    public let baseURL: URL
    public var auth: ShelfmarkAuth
    /// Sent with every request (for example a reverse proxy's access token). Never overrides
    /// the authentication header.
    public var customHeaders: [String: String]
    public var userAgent: String
    /// Ordinary requests.
    public var timeout: TimeInterval
    /// `/api/releases` is synchronous and may search sources for up to the server's
    /// `release_search_timeout` (300 s by default).
    public var releaseSearchTimeout: TimeInterval

    public init(
        serverURL: String,
        auth: ShelfmarkAuth,
        customHeaders: [String: String] = [:],
        userAgent: String = "Colophon",
        timeout: TimeInterval = 30,
        releaseSearchTimeout: TimeInterval = 315
    ) throws {
        guard let url = Self.normalizedURL(serverURL) else { throw ShelfmarkError.invalidServerURL }
        if auth.isAPIKey, url.scheme == "http", !Self.isLoopback(host: url.host ?? "") {
            throw ShelfmarkError.httpsRequired
        }
        baseURL = url
        self.auth = auth
        self.customHeaders = customHeaders
        self.userAgent = userAgent
        self.timeout = timeout
        self.releaseSearchTimeout = releaseSearchTimeout
    }

    /// Accepts `host`, `host:port`, or a full URL; adds `https://` when no scheme is given and
    /// drops a trailing slash or a pasted `/api` suffix.
    public static func normalizedURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.lowercased().hasSuffix("/api") { trimmed.removeLast(4) }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.query == nil, components.fragment == nil
        else { return nil }
        return components.url
    }

    /// Loopback only: `localhost`, 127.0.0.0/8 and `::1`. A LAN address is not loopback; an API
    /// key (full admin) must not cross a network in the clear.
    public static func isLoopback(host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        let parts = host.split(separator: ".")
        return parts.count == 4 && parts.first == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    /// True when requests travel unencrypted.
    public var isPlainHTTP: Bool { baseURL.scheme == "http" }
}
#endif
