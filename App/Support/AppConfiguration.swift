import Foundation

/// Build-time identifiers and launch switches.
enum AppConfiguration {
    /// App Group shared with the later share extension and widget (Info.plist `ColophonAppGroup`).
    static let appGroup: String? = Bundle.main.object(forInfoDictionaryKey: "ColophonAppGroup") as? String

    /// Shared Keychain access group, team prefix included (Info.plist `ColophonKeychainAccessGroup`).
    static let keychainAccessGroup: String? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "ColophonKeychainAccessGroup") as? String,
              !value.hasPrefix("$(")
        else { return nil }
        return value
    }()

    /// Launch environment `COLOPHON_UITEST_RESET=1`: start signed out with an empty library
    /// (UI tests). Login attempt history is kept so tests cannot exceed the login rate limit.
    static var resetOnLaunch: Bool {
        ProcessInfo.processInfo.environment["COLOPHON_UITEST_RESET"] == "1"
    }

    /// True inside unit-test runs (the app is the test host and must not start syncing).
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            && ProcessInfo.processInfo.environment["COLOPHON_UITEST_RESET"] == nil
    }
}
