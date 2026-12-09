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
        var id: String { rawValue }
        var label: String { self == .apiKey ? "API Key" : "Username and Password" }
    }

    var serverURL: String
    var method: Method
    var apiKey: String = ""
    var apiKeyHeader: ShelfmarkAuth.APIKeyHeader = .bearer
    var username: String = ""
    var password: String = ""
    var customHeaders: [CustomHeader] = []

    var auth: ShelfmarkAuth {
        switch method {
        case .apiKey: .apiKey(apiKey, header: apiKeyHeader)
        case .password: .password(username: username, password: password)
        }
    }

    /// The client configuration; throws `ShelfmarkError.httpsRequired` / `.invalidServerURL`.
    func configuration() throws -> ShelfmarkConfiguration {
        var headers: [String: String] = [:]
        for header in customHeaders where !header.name.trimmingCharacters(in: .whitespaces).isEmpty {
            headers[header.name.trimmingCharacters(in: .whitespaces)] = header.value
        }
        return try ShelfmarkConfiguration(serverURL: serverURL, auth: auth, customHeaders: headers, userAgent: "Colophon")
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
