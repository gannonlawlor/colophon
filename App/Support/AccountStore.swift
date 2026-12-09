import CWAClient
import Foundation
import os
import Security

/// The signed-in account: everything needed to reconnect without asking the user.
struct StoredAccount: Codable, Sendable, Equatable {
    /// The ways to reach the server, in the user's order of preference (never empty). The first
    /// address that answers is used (`ConnectionCoordinator`).
    var addresses: [ServerAddress]
    var username: String
    var password: String
    /// Addresses checked to lead to this library (the sign-in address, and others once checked).
    var verifiedAddressIDs: Set<UUID>
    /// The host cover caches and offline thumbnails are filed under. Fixed when the profile is
    /// created (the first address's host, or the old single URL's host), so switching or
    /// reordering addresses keeps the caches.
    var cacheHost: String

    var credentials: Credentials {
        Credentials(username: username, password: password)
    }

    /// The first address (the preferred one).
    var primary: ServerAddress { addresses[0] }
    var serverURL: String { primary.url }
    var customHeaders: [CustomHeader] { primary.headers }

    init(addresses: [ServerAddress], username: String, password: String,
         verifiedAddressIDs: Set<UUID>? = nil, cacheHost: String? = nil) {
        precondition(!addresses.isEmpty, "a profile has at least one address")
        self.addresses = addresses
        self.username = username
        self.password = password
        self.verifiedAddressIDs = verifiedAddressIDs ?? [addresses[0].id]
        self.cacheHost = cacheHost ?? Self.host(of: addresses[0].url)
    }

    /// One address (the connection screen's first sign-in, tests).
    init(serverURL: String, username: String, password: String, customHeaders: [CustomHeader]) {
        self.init(addresses: [ServerAddress(url: serverURL, headers: customHeaders)], username: username, password: password)
    }

    static func host(of url: String) -> String {
        (try? ServerConfiguration.normalise(url))?.host() ?? url
    }

    func address(_ id: UUID?) -> ServerAddress? {
        id.flatMap { id in addresses.first { $0.id == id } }
    }

    // MARK: Codable (with the single-URL layout of Phases 0–6)

    private enum CodingKeys: String, CodingKey {
        case addresses, username, password, verifiedAddressIDs, cacheHost
        case serverURL, customHeaders // legacy, still written for a share extension of an older build
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        username = try container.decode(String.self, forKey: .username)
        password = try container.decode(String.self, forKey: .password)
        if let list = try container.decodeIfPresent([ServerAddress].self, forKey: .addresses), !list.isEmpty {
            addresses = list
            verifiedAddressIDs = try container.decodeIfPresent(Set<UUID>.self, forKey: .verifiedAddressIDs) ?? [list[0].id]
            cacheHost = try container.decodeIfPresent(String.self, forKey: .cacheHost) ?? Self.host(of: list[0].url)
        } else {
            // Migration: the one URL becomes the first (verified) address; the cache host stays.
            let url = try container.decode(String.self, forKey: .serverURL)
            let headers = try container.decodeIfPresent([CustomHeader].self, forKey: .customHeaders) ?? []
            let address = ServerAddress(url: url, headers: headers)
            addresses = [address]
            verifiedAddressIDs = [address.id]
            cacheHost = Self.host(of: url)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(addresses, forKey: .addresses)
        try container.encode(username, forKey: .username)
        try container.encode(password, forKey: .password)
        try container.encode(verifiedAddressIDs, forKey: .verifiedAddressIDs)
        try container.encode(cacheHost, forKey: .cacheHost)
        try container.encode(serverURL, forKey: .serverURL)
        try container.encode(customHeaders, forKey: .customHeaders)
    }
}

/// Which address the app used last, shared through the App Group so the share extension starts
/// with the address that worked (it has no time to probe them all).
enum ActiveAddressRecord {
    static let key = "connection.activeAddressID"

    static func load(defaults: UserDefaults?) -> UUID? {
        (defaults ?? .standard).string(forKey: key).flatMap(UUID.init(uuidString:))
    }

    static func save(_ id: UUID?, defaults: UserDefaults?) {
        (defaults ?? .standard).set(id?.uuidString, forKey: key)
    }
}

/// Persistence for the account. The app uses the Keychain; tests use an in-memory store.
protocol AccountStoring: Sendable {
    func load() throws -> StoredAccount?
    func save(_ account: StoredAccount) throws
    func delete() throws
}

/// Keeps the account (URL, username, password, custom headers: header values may be gateway
/// secrets) as one generic-password item in the shared access group, readable after first
/// unlock so the share extension and background work can use it.
struct KeychainAccountStore: AccountStoring {
    let service: String
    let accessGroup: String?
    private static let logger = Logger(subsystem: "com.jackabee.colophon", category: "Keychain")

    init(service: String = "com.jackabee.colophon.account", accessGroup: String? = AppConfiguration.keychainAccessGroup) {
        self.service = service
        self.accessGroup = accessGroup
    }

    struct KeychainError: Error, LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Keychain error \(status)" }
    }

    private func query(group: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "account",
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    func load() throws -> StoredAccount? {
        var query = query(group: accessGroup)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecMissingEntitlement, accessGroup != nil {
            var fallback = self.query(group: nil)
            fallback[kSecReturnData as String] = true
            fallback[kSecMatchLimit as String] = kSecMatchLimitOne
            status = SecItemCopyMatching(fallback as CFDictionary, &result)
        }
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return try JSONDecoder().decode(StoredAccount.self, from: data)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    func save(_ account: StoredAccount) throws {
        let data = try JSONEncoder().encode(account)
        try delete()
        var status = add(data, group: accessGroup)
        if status == errSecMissingEntitlement, accessGroup != nil {
            Self.logger.warning("Shared keychain group unavailable; storing the account in the app's own group")
            status = add(data, group: nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    #if DEBUG
    /// Stores raw item data as an older build wrote it (the migration UI test).
    func saveRaw(_ data: Data) throws {
        try delete()
        var status = add(data, group: accessGroup)
        if status == errSecMissingEntitlement, accessGroup != nil { status = add(data, group: nil) }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
    #endif

    private func add(_ data: Data, group: String?) -> OSStatus {
        var attributes = query(group: group)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    func delete() throws {
        for group in [accessGroup, nil] {
            let status = SecItemDelete(query(group: group) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement else {
                throw KeychainError(status: status)
            }
        }
    }
}

/// In-memory account store (tests, previews).
final class InMemoryAccountStore: AccountStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var account: StoredAccount?

    init(_ account: StoredAccount? = nil) {
        self.account = account
    }

    func load() throws -> StoredAccount? { lock.withLock { account } }
    func save(_ account: StoredAccount) throws { lock.withLock { self.account = account } }
    func delete() throws { lock.withLock { account = nil } }
}

/// Supplies the stored credentials to `CWAClient` for silent re-login and HTTP Basic routes.
struct StoredCredentialProvider: CredentialProvider {
    let store: any AccountStoring

    func credentials() async -> Credentials? {
        (try? store.load())?.credentials
    }
}
