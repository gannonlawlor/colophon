import CWAClient
import Foundation
import os
import Security

/// The signed-in account: everything needed to reconnect without asking the user.
struct StoredAccount: Codable, Sendable, Equatable {
    var serverURL: String
    var username: String
    var password: String
    var customHeaders: [CustomHeader]

    var credentials: Credentials {
        Credentials(username: username, password: password)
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
