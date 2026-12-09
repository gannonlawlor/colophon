#if SHELFMARK
import Foundation

/// An error body: `{"error", "message"?, "code"?, "required_mode"?}` plus the HTTP status.
public struct ShelfmarkServerError: Sendable, Equatable {
    public var status: Int
    /// `message` when present (the web UI prefers it), else `error`.
    public var message: String?
    /// Machine-readable reason, e.g. `policy_requires_request`, `download_not_owned`.
    public var code: String?
    /// The policy mode the user needs instead, on policy refusals.
    public var requiredMode: ShelfmarkPolicyMode?

    public init(status: Int, message: String? = nil, code: String? = nil, requiredMode: ShelfmarkPolicyMode? = nil) {
        self.status = status
        self.message = message
        self.code = code
        self.requiredMode = requiredMode
    }

    static func parse(status: Int, body: Data) -> ShelfmarkServerError {
        let json = (try? ShelfmarkJSONReading.value(body)).map(ShelfmarkJSONObject.init) ?? ShelfmarkJSONObject(nil)
        let message = json.text("message") ?? json.text("error")
            ?? String(decoding: body.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return ShelfmarkServerError(
            status: status,
            message: message,
            code: json.text("code"),
            requiredMode: json.text("required_mode").map(ShelfmarkPolicyMode.init(rawValue:))
        )
    }
}

/// Every failure `ShelfmarkClient` reports. Nothing else escapes it except `CancellationError`.
public enum ShelfmarkError: Error, Sendable, Equatable {
    /// The server address is not a usable http(s) URL.
    case invalidServerURL
    /// An API key would travel over plain http to a non-loopback address.
    case httpsRequired
    /// No response (offline, refused, DNS, TLS). The text is for display.
    case network(String)
    case timedOut
    /// No valid session or key (HTTP 401 outside the login call).
    case unauthorized
    /// The login call rejected the username or password; the server's text.
    case invalidCredentials(String)
    /// Too many failed logins (HTTP 429); the server's text.
    case lockedOut(String)
    /// Password sign-in is not possible in this auth mode (proxy, OIDC, none).
    case passwordLoginUnavailable(ShelfmarkAuthMode)
    /// The route needs an admin (HTTP 403 "Admin access required").
    case adminRequired
    /// The request policy refused the action; `required_mode` says what to do instead.
    case policy(ShelfmarkServerError)
    /// Any other non-success answer.
    case server(ShelfmarkServerError)
    /// A success status with a body this client cannot read.
    case decoding(String)

    /// The server's own error, when it sent one.
    public var serverError: ShelfmarkServerError? {
        switch self {
        case .policy(let error), .server(let error): return error
        default: return nil
        }
    }

    /// True for errors that mean "the server cannot be reached right now".
    public var isConnectivity: Bool {
        switch self {
        case .network, .timedOut: return true
        case .server(let error): return error.status == 502 || error.status == 503 || error.status == 504
        default: return false
        }
    }
}

extension ShelfmarkError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "Enter the server address, for example https://shelfmark.example.com."
        case .httpsRequired:
            return "An API key must be sent over HTTPS. Use an https:// address (plain http is allowed only for this device's own loopback address)."
        case .network(let text):
            return "Could not reach the Shelfmark server. \(text)"
        case .timedOut:
            return "The Shelfmark server took too long to answer."
        case .unauthorized:
            return "Shelfmark did not accept the sign-in. Check the API key or sign in again."
        case .invalidCredentials(let text), .lockedOut(let text):
            return text
        case .passwordLoginUnavailable(let mode):
            return "This Shelfmark server uses \(mode.displayName) sign-in, which Colophon cannot do with a password. Use an API key instead."
        case .adminRequired:
            return "Only a Shelfmark admin can do that."
        case .policy(let error):
            return error.message ?? "Shelfmark's request policy does not allow that."
        case .server(let error):
            if let message = error.message { return message }
            return "Shelfmark answered with an error (\(error.status))."
        case .decoding(let text):
            return "Shelfmark sent something Colophon could not read. \(text)"
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
#endif
