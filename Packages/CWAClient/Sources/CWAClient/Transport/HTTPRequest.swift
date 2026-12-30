import Foundation

/// A transport-independent description of one CWA request. Route wrappers build these;
/// `RequestBuilder` turns them into `URLRequest`s and `CWASession` sends them.
public struct HTTPRequest: Sendable, Equatable {
    public enum Method: String, Sendable {
        case get = "GET"
        case post = "POST"
        case put = "PUT"
        /// CWA 5's JSON API only.
        case patch = "PATCH"
        case delete = "DELETE"
        /// Capability probes only: Flask answers it itself (no view, no login check, no CSRF).
        case options = "OPTIONS"
    }

    /// How the request authenticates.
    public enum Auth: Sendable, Equatable {
        /// Session cookies (internal web routes). Expiry triggers one silent re-login.
        case session
        /// HTTP Basic with the provider's credentials (OPDS, `/ajax/book/<uuid>`).
        /// Never sends or stores cookies, so it cannot disturb the session.
        case basic
        /// No authentication (`/health`, the login page itself).
        case none
        /// No authentication and no cookies: looks at the server as a signed-out visitor
        /// would (the login page while signed in, address probes) without touching the session.
        case anonymous
    }

    /// What kind of body the caller expects back; drives logged-out detection and error mapping.
    public enum Expectation: Sendable, Equatable {
        case json
        case html
        case xml
        /// Any body (images, files, empty responses).
        case any
    }

    public var method: Method
    /// Route path below the server's base URL, e.g. `/ajax/listbooks`.
    public var path: String
    public var query: [URLQueryItem]
    public var body: RequestBody
    public var auth: Auth
    public var expects: Expectation
    /// Extra headers for this request only (e.g. `X-Requested-With` for the shelf routes).
    public var headers: [String: String]
    /// Whether a POST carries the CSRF token. True for every POST except `/login`,
    /// which sends the token it scraped from the login page itself.
    public var attachesCSRF: Bool
    /// Overrides the configuration's timeout (slow routes such as metadata provider searches).
    public var timeout: TimeInterval?
    /// Whether the request is sent again after a silent re-login. True for reads (GET, and the
    /// few POST routes that only read); writes are never replayed (`CWAError.sessionRenewed`).
    public var replaysAfterRelogin: Bool

    public init(
        method: Method = .get,
        path: String,
        query: [URLQueryItem] = [],
        body: RequestBody = .none,
        auth: Auth = .session,
        expects: Expectation = .json,
        headers: [String: String] = [:],
        attachesCSRF: Bool? = nil,
        timeout: TimeInterval? = nil,
        replaysAfterRelogin: Bool? = nil
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.auth = auth
        self.expects = expects
        self.headers = headers
        self.attachesCSRF = attachesCSRF ?? ([.post, .patch, .delete].contains(method) && auth == .session)
        self.timeout = timeout
        self.replaysAfterRelogin = replaysAfterRelogin ?? (method == .get)
    }
}

/// Request bodies CWA accepts. Phase 3 write routes use all three.
public enum RequestBody: Sendable, Equatable {
    case none
    /// `application/x-www-form-urlencoded`, fields in order (keys may repeat).
    case form([FormField])
    /// `application/json`, already encoded.
    case json(Data)
    /// `multipart/form-data` (full edit form, cover and book uploads).
    case multipart(MultipartForm)

    /// A JSON body from an `Encodable` value.
    public static func json<T: Encodable>(_ value: T) throws -> RequestBody {
        .json(try JSONEncoder().encode(value))
    }
}

/// One `name=value` pair of a form body.
public struct FormField: Sendable, Equatable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

/// A multipart body under construction.
public struct MultipartForm: Sendable, Equatable {
    public struct Part: Sendable, Equatable {
        public var name: String
        public var filename: String?
        public var contentType: String?
        public var data: Data
    }

    public private(set) var parts: [Part] = []
    public let boundary: String

    public init(boundary: String = "colophon-" + UUID().uuidString) {
        self.boundary = boundary
    }

    /// Adds a text field.
    public mutating func add(_ name: String, _ value: String) {
        parts.append(Part(name: name, filename: nil, contentType: nil, data: Data(value.utf8)))
    }

    /// Adds a file field.
    public mutating func addFile(_ name: String, filename: String, contentType: String, data: Data) {
        parts.append(Part(name: name, filename: filename, contentType: contentType, data: data))
    }

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    /// The encoded body.
    public func encoded() -> Data {
        var out = Data()
        func line(_ text: String) { out.append(Data((text + "\r\n").utf8)) }
        for part in parts {
            line("--\(boundary)")
            let name = Self.escape(part.name)
            if let filename = part.filename {
                line("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(Self.escape(filename))\"")
                line("Content-Type: \(part.contentType ?? "application/octet-stream")")
            } else {
                line("Content-Disposition: form-data; name=\"\(name)\"")
            }
            line("")
            out.append(part.data)
            line("")
        }
        line("--\(boundary)--")
        return out
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\"", with: "%22")
    }
}

/// Form encoding the way Flask/Werkzeug decodes it.
enum FormEncoding {
    // ASCII only: `CharacterSet.alphanumerics` would let non-ASCII letters through unencoded.
    private static let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._*"
    )

    static func encode(_ fields: [FormField]) -> Data {
        let text = fields.map { field in
            "\(escape(field.name))=\(escape(field.value))"
        }.joined(separator: "&")
        return Data(text.utf8)
    }

    static func escape(_ text: String) -> String {
        // Space as %20 is accepted by Werkzeug and avoids any `+` ambiguity.
        text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
