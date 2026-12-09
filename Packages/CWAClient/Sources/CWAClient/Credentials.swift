import Foundation

/// A CWA username and password. Used for the form login and for HTTP Basic routes
/// (OPDS, `/ajax/book/<uuid>`).
public struct Credentials: Sendable, Equatable, Codable {
    public var username: String
    public var password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }

    /// The `Authorization` header value for HTTP Basic.
    var basicAuthorization: String {
        let token = Data("\(username):\(password)".utf8).base64EncodedString()
        return "Basic \(token)"
    }
}

/// Supplies credentials when the client needs them: for a silent re-login after the session
/// expired, and for HTTP Basic routes. The app backs this with the Keychain.
public protocol CredentialProvider: Sendable {
    /// The current credentials, or `nil` when none are stored.
    func credentials() async -> Credentials?
}

/// A fixed credential provider, for tests and for the connection screen before anything is stored.
public struct StaticCredentialProvider: CredentialProvider {
    private let value: Credentials?

    public init(_ value: Credentials?) {
        self.value = value
    }

    public func credentials() async -> Credentials? { value }
}
