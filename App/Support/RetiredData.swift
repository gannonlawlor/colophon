import Foundation
import Security

/// Data left on the device by features that no longer exist.
///
/// The Shelfmark integration (removed on 2026-12-10, after TestFlight 0.1 (3)) kept its server
/// address with an API key or password in a Keychain item, and a few preferences. Nothing reads
/// them any more, and an update does not remove them, so the live app deletes them at launch.
enum RetiredData {
    static let shelfmarkKeychainService = "com.jackabee.colophon.shelfmark"
    static let shelfmarkPreferenceKeys = [
        "shelfmark.formatOrder", "shelfmark.showsFindBookTab", "shelfmark.watchedDownloads",
        "shelfmark.importWatch", "shelfmark.importGiveUpMinutes",
    ]

    /// Recently Added and Shelves could be switched on as tabs until 2026-12-11, when the Home
    /// tab took both in.
    static let optionalTabPreferenceKeys = ["tabs.recentlyAdded", "tabs.shelves"]

    static func remove(defaults: UserDefaults) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: shelfmarkKeychainService,
            kSecUseDataProtectionKeychain as String: true,
        ] as CFDictionary)
        removePreferences(from: defaults)
    }

    static func removePreferences(from defaults: UserDefaults) {
        for key in shelfmarkPreferenceKeys + optionalTabPreferenceKeys { defaults.removeObject(forKey: key) }
    }
}
