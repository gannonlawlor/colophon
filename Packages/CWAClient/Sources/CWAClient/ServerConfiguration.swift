import Foundation

/// A header sent with every request, for a reverse proxy or an authentication gateway in front of CWA.
public struct CustomHeader: Sendable, Hashable, Codable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// Where the server is and how every request to it must look.
///
/// The base URL may carry a path prefix (`https://host/calibre`); every route is resolved
/// below it. The User-Agent is fixed for the lifetime of a configuration because CWA's
/// default "strong" session protection logs a session out when the User-Agent changes.
public struct ServerConfiguration: Sendable, Equatable {
    /// Normalised base URL: scheme + host (+ port) + optional path prefix, no trailing slash,
    /// no query or fragment.
    public let baseURL: URL
    /// Extra headers attached to every request, including cover and download requests.
    public var customHeaders: [CustomHeader]
    /// The one User-Agent used for every request.
    public let userAgent: String
    /// Per-request timeout.
    public var timeout: TimeInterval

    /// The User-Agent the app uses. Do not vary it per request or per component.
    public static let defaultUserAgent = "Colophon/1 (iOS; CWAClient)"

    /// Creates a configuration from user input such as `cwa.example.ts.net`,
    /// `https://host:8083/` or `https://host/calibre/`.
    ///
    /// A missing scheme defaults to `https`. Throws `URLError(.badURL)` for anything that is
    /// not an http(s) URL with a host.
    public init(
        serverURL: String,
        customHeaders: [CustomHeader] = [],
        userAgent: String = ServerConfiguration.defaultUserAgent,
        timeout: TimeInterval = 60
    ) throws {
        self.baseURL = try Self.normalise(serverURL)
        self.customHeaders = customHeaders.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        self.userAgent = userAgent
        self.timeout = timeout
    }

    /// Normalises user input into a base URL (see `init(serverURL:)`).
    public static func normalise(_ input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw URLError(.badURL) }
        if !text.contains("://") { text = "https://" + text }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty
        else { throw URLError(.badURL) }
        components.scheme = scheme
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        guard let url = components.url else { throw URLError(.badURL) }
        return url
    }

    /// The path prefix below which CWA is mounted, `""` when it is at the root.
    public var pathPrefix: String {
        URLComponents(url: baseURL, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
    }

    /// The address's own headers include `Authorization` (a reverse proxy's HTTP Basic password,
    /// or a gateway's token): it goes on every request and HTTP Basic routes cannot carry CWA's.
    public var carriesOwnAuthorization: Bool {
        customHeaders.contains { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Authorization") == .orderedSame }
    }

    /// Resolves a route path (`/ajax/listbooks`) plus query items against the base URL.
    public func url(for path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        let route = path.hasPrefix("/") ? path : "/" + path
        components.percentEncodedPath = pathPrefix + route
        // Encode explicitly: URLComponents leaves `+`, `&` and `=` alone in some positions,
        // and Werkzeug decodes `+` as a space.
        components.percentEncodedQuery = query.isEmpty ? nil : query.map { item in
            let name = FormEncoding.escape(item.name)
            guard let value = item.value else { return name }
            return name + "=" + FormEncoding.escape(value)
        }.joined(separator: "&")
        return components.url ?? baseURL
    }

    /// Strips the path prefix from a server-relative path such as a `Location` header,
    /// so `/calibre/login?next=…` becomes `/login`.
    func routePath(ofServerPath serverPath: String) -> String {
        let pathOnly = serverPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? serverPath
        let prefix = pathPrefix
        if !prefix.isEmpty, pathOnly.hasPrefix(prefix) {
            let rest = String(pathOnly.dropFirst(prefix.count))
            return rest.isEmpty ? "/" : rest
        }
        return pathOnly
    }
}
