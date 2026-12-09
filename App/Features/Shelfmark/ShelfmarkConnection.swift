#if SHELFMARK
import CWAClient
import Foundation
import os
import Security

/// The Shelfmark connection as stored: one Keychain item (the key, password and header values
/// are all secrets), separate from the CWA account.
struct StoredShelfmarkConnection: Codable, Sendable, Equatable {
    enum Method: String, Codable, Sendable, CaseIterable, Identifiable {
        case apiKey
        case password
        /// The library (CWA) account's username and password, read from the CWA Keychain item each
        /// time a client is made; nothing is copied into this item. Only for servers whose
        /// `auth_mode` is `cwa` (Shelfmark checks the password against CWA's app.db). Cookies are
        /// never shared between the two servers: Shelfmark gets its own session.
        case libraryAccount
        var id: String { rawValue }
        var label: String {
            switch self {
            case .apiKey: "API Key"
            case .password: "Username and Password"
            case .libraryAccount: "My Library Sign-In"
            }
        }
    }

    var serverURL: String
    var method: Method
    var apiKey: String = ""
    var apiKeyHeader: ShelfmarkAuth.APIKeyHeader = .bearer
    var username: String = ""
    var password: String = ""
    var customHeaders: [CustomHeader] = []
    /// Other ways to reach the same Shelfmark, after `serverURL` in order of preference (stored
    /// optional so items saved before Phase 7 decode). The first that answers is used.
    private var alternateList: [ServerAddress]?
    private var primaryLabel: String?
    private var primaryID: UUID?
    /// Who the connection signed in as, and where: an alternate address is used only when it
    /// shows the same server version, sign-in mode and account.
    var identity: ShelfmarkServerIdentity?

    private enum CodingKeys: String, CodingKey {
        case serverURL, method, apiKey, apiKeyHeader, username, password, customHeaders
        case alternateList = "alternates", primaryLabel, primaryID, identity
    }

    init(serverURL: String, method: Method, apiKey: String = "", apiKeyHeader: ShelfmarkAuth.APIKeyHeader = .bearer,
         username: String = "", password: String = "", customHeaders: [CustomHeader] = []) {
        self.serverURL = serverURL
        self.method = method
        self.apiKey = apiKey
        self.apiKeyHeader = apiKeyHeader
        self.username = username
        self.password = password
        self.customHeaders = customHeaders
    }

    /// Items saved before Phase 7 have no id for their one address; it gets this fixed one.
    static let legacyPrimaryID = UUID(uuidString: "5E1F0000-0000-4000-8000-000000000001")!

    var alternates: [ServerAddress] {
        get { alternateList ?? [] }
        set { alternateList = newValue.isEmpty ? nil : newValue }
    }

    /// Every address in order: the main one (`serverURL`, `customHeaders`) first.
    var addresses: [ServerAddress] {
        get {
            [ServerAddress(id: primaryID ?? Self.legacyPrimaryID, url: serverURL, label: primaryLabel ?? "", headers: customHeaders)]
                + alternates
        }
        set {
            guard let first = newValue.first else { return }
            primaryID = first.id
            serverURL = first.url
            primaryLabel = first.label.isEmpty ? nil : first.label
            customHeaders = first.headers
            alternates = Array(newValue.dropFirst())
        }
    }

    /// The same connection at another of its addresses.
    func at(_ address: ServerAddress) -> StoredShelfmarkConnection {
        var copy = self
        copy.serverURL = address.url
        copy.customHeaders = address.headers
        return copy
    }

    /// The client's authentication. `libraryCredentials` is the CWA account's username and
    /// password (used only by `.libraryAccount`); throws `ShelfmarkConnectionError` when that
    /// method has no library password to use.
    func auth(libraryCredentials: Credentials?) throws -> ShelfmarkAuth {
        switch method {
        case .apiKey: return .apiKey(apiKey, header: apiKeyHeader)
        case .password: return .password(username: username, password: password)
        case .libraryAccount:
            guard let libraryCredentials, !libraryCredentials.password.isEmpty else {
                throw ShelfmarkConnectionError.noLibraryPassword
            }
            return .password(username: libraryCredentials.username, password: libraryCredentials.password)
        }
    }

    /// The client configuration; throws `ShelfmarkError.httpsRequired` / `.invalidServerURL`, or
    /// `ShelfmarkConnectionError.noLibraryPassword`.
    func configuration(libraryCredentials: Credentials?) throws -> ShelfmarkConfiguration {
        var headers: [String: String] = [:]
        for header in customHeaders where !header.name.trimmingCharacters(in: .whitespaces).isEmpty {
            headers[header.name.trimmingCharacters(in: .whitespaces)] = header.value
        }
        return try ShelfmarkConfiguration(serverURL: serverURL, auth: auth(libraryCredentials: libraryCredentials),
                                          customHeaders: headers, userAgent: "Colophon")
    }
}

/// What makes two addresses the same Shelfmark for this connection (Shelfmark has no library
/// identity of its own to compare; see API_NOTES).
struct ShelfmarkServerIdentity: Codable, Sendable, Equatable {
    var version: String?
    var authMode: String
    var username: String

    init(version: String?, authMode: String, username: String) {
        self.version = version
        self.authMode = authMode
        self.username = username.lowercased()
    }

    init(_ info: ShelfmarkAccountInfo) {
        version = info.version
        authMode = info.authMode.rawValue
        username = info.username.lowercased()
    }
}

enum ShelfmarkConnectionError: Error, LocalizedError, Equatable {
    /// "My Library Sign-In" chosen, but the library account has no stored password (it signs in
    /// with the browser or by headers, or nobody is signed in).
    case noLibraryPassword

    var errorDescription: String? {
        "Your library sign-in has no saved password (it uses the browser or a gateway), so Shelfmark cannot reuse it. Choose Username and Password instead."
    }
}

/// What the connection screen suggests once it knows the server's `auth_mode` (from the
/// unauthenticated `/api/auth/check`). Pure, so it is unit-tested.
struct ShelfmarkSignInAdvice: Equatable {
    /// The method to preselect, when the advice is strong enough to change the user's choice.
    var suggestedMethod: StoredShelfmarkConnection.Method?
    /// Methods worth offering for this server, in order.
    var offeredMethods: [StoredShelfmarkConnection.Method]
    /// One plain sentence under the method picker.
    var note: String?

    /// - Parameters:
    ///   - authMode: `nil` until the server answered.
    ///   - libraryUsername: the CWA account's username when it has a stored password.
    static func make(authMode: ShelfmarkAuthMode?, libraryUsername: String?) -> ShelfmarkSignInAdvice {
        let all: [StoredShelfmarkConnection.Method] = [.apiKey, .password]
        guard let authMode else { return ShelfmarkSignInAdvice(suggestedMethod: nil, offeredMethods: all, note: nil) }
        switch authMode {
        case .cwa:
            if let libraryUsername {
                return ShelfmarkSignInAdvice(
                    suggestedMethod: .libraryAccount, offeredMethods: [.libraryAccount, .password, .apiKey],
                    note: "This Shelfmark signs in with your Calibre-Web account. Colophon can use your library sign-in (\(libraryUsername)) so you do not type it again.")
            }
            return ShelfmarkSignInAdvice(
                suggestedMethod: .password, offeredMethods: [.password, .apiKey],
                note: "This Shelfmark signs in with Calibre-Web accounts. Your library sign-in has no saved password, so enter your Calibre-Web username and password.")
        case .builtin:
            return ShelfmarkSignInAdvice(suggestedMethod: nil, offeredMethods: all,
                                         note: "This Shelfmark has its own accounts (built-in sign-in).")
        case .oidc, .proxy:
            return ShelfmarkSignInAdvice(
                suggestedMethod: .apiKey, offeredMethods: [.apiKey],
                note: "This Shelfmark signs in through \(authMode == .oidc ? "a single sign-on provider" : "a reverse proxy"), which Colophon cannot use. Use the server's API key.")
        case .none:
            return ShelfmarkSignInAdvice(suggestedMethod: nil, offeredMethods: all,
                                         note: "This Shelfmark does not ask anyone to sign in.")
        default:
            return ShelfmarkSignInAdvice(suggestedMethod: nil, offeredMethods: all, note: nil)
        }
    }
}

extension ShelfmarkAuth.APIKeyHeader: Codable {}

protocol ShelfmarkConnectionStoring: Sendable {
    func load() throws -> StoredShelfmarkConnection?
    func save(_ connection: StoredShelfmarkConnection) throws
    func delete() throws
}

/// One generic-password item (service `com.jackabee.colophon.shelfmark`), this device only,
/// readable after first unlock.
struct KeychainShelfmarkConnectionStore: ShelfmarkConnectionStoring {
    var service = "com.jackabee.colophon.shelfmark"

    struct KeychainError: Error, LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Keychain error \(status)" }
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "connection",
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    func load() throws -> StoredShelfmarkConnection? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return try JSONDecoder().decode(StoredShelfmarkConnection.self, from: data)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    func save(_ connection: StoredShelfmarkConnection) throws {
        try delete()
        var attributes = query
        attributes[kSecValueData as String] = try JSONEncoder().encode(connection)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

final class InMemoryShelfmarkConnectionStore: ShelfmarkConnectionStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var connection: StoredShelfmarkConnection?

    init(_ connection: StoredShelfmarkConnection? = nil) {
        self.connection = connection
    }

    func load() throws -> StoredShelfmarkConnection? { lock.withLock { connection } }
    func save(_ connection: StoredShelfmarkConnection) throws { lock.withLock { self.connection = connection } }
    func delete() throws { lock.withLock { connection = nil } }
}

/// What the connected account is and may do, from a successful validation.
struct ShelfmarkAccountInfo: Sendable, Equatable {
    /// `v1.8.0`.
    var version: String?
    var username: String
    var displayName: String?
    var isAdmin: Bool
    var authMode: ShelfmarkAuthMode
    var config: ShelfmarkServerConfig
    var metadata: ShelfmarkMetadataConfig?
    var capabilities: ShelfmarkCapabilities

    static let testedVersion = "v1.8.0"
    var isTestedVersion: Bool { version == Self.testedVersion }

    /// "Reader (reader)".
    var who: String {
        if let displayName, displayName.caseInsensitiveCompare(username) != .orderedSame { return "\(displayName) (\(username))" }
        return displayName ?? username
    }

    var role: String { isAdmin ? "Admin" : "User" }

    /// One line per thing the account can do, for Settings and the connection screen.
    var abilities: [String] {
        var lines: [String] = []
        let sources = capabilities.enabledSources()
        if sources.isEmpty {
            lines.append("Search books. No release source is enabled on this server, so there is nothing to download from yet.")
        } else {
            switch capabilities.bookMode() {
            case .download: lines.append("Download books directly")
            case .requestRelease: lines.append("Request a specific release; an admin approves it")
            case .requestBook: lines.append("Request books; an admin chooses the release")
            default: lines.append("Search only (downloads are blocked by policy)")
            }
        }
        if sources.isEmpty, capabilities.canRequestBook() { lines.append("Request books; an admin approves them") }
        if capabilities.canReviewRequests { lines.append("Approve or decline other users' requests") }
        return lines
    }

    /// Series lookups ("Find missing books") need a provider with the `view_series` capability.
    var seriesCapability: ShelfmarkMetadataConfig.Capability? { metadata?.seriesCapability }
}

/// Connects to a server and learns what the account may do.
enum ShelfmarkConnector {
    enum Step: String, Sendable {
        case reaching = "Reaching the server…"
        case signingIn = "Signing in…"
        case reading = "Reading what you may do…"
    }

    static func validate(_ client: ShelfmarkClient, progress: @MainActor (Step) -> Void = { _ in }) async throws -> ShelfmarkAccountInfo {
        await progress(.reaching)
        _ = try await client.health()
        let check = try await client.authCheck()
        if case .password = client.configuration.auth {
            if !check.authMode.supportsPasswordLogin { throw ShelfmarkError.passwordLoginUnavailable(check.authMode) }
            await progress(.signingIn)
            try await client.signIn()
        }
        await progress(.reading)
        let config = try await client.serverConfig()
        let user: ShelfmarkUser
        if check.authMode == .none {
            user = ShelfmarkUser(id: nil, username: "admin", displayName: "Everyone (no sign-in)", role: "admin")
        } else {
            user = try await client.currentUser()
        }
        let policy = try? await client.requestPolicy()
        let sources = (try? await client.releaseSources()) ?? []
        let metadata = try? await client.metadataConfig(contentType: .ebook)
        let capabilities = ShelfmarkCapabilities(isAdmin: user.isAdmin, policy: policy, sources: sources,
                                                 policyBypassed: check.authMode == .none)
        return ShelfmarkAccountInfo(version: config.releaseVersion, username: user.username, displayName: user.displayName,
                                    isAdmin: user.isAdmin, authMode: check.authMode, config: config, metadata: metadata,
                                    capabilities: capabilities)
    }
}
#endif
