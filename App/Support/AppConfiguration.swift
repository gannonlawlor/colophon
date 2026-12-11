import CWAClient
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

    /// Debug launch argument `-ColophonSyntheticBooks <n>`: browse `n` synthetic books instead of
    /// the real library (stress test for lists and queries). Ignored in release builds.
    static var syntheticBookCount: Int {
        #if DEBUG
        UserDefaults.standard.integer(forKey: "ColophonSyntheticBooks")
        #else
        0
        #endif
    }

    /// Debug launch argument `-ColophonFrameGapMonitor YES`: show `FrameGapOverlay` (late frames
    /// while scrolling, for the large-library UI test). Ignored in release builds.
    static var showsFrameGapMonitor: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "ColophonFrameGapMonitor")
        #else
        false
        #endif
    }

    /// Debug launch environment `COLOPHON_UITEST_SIGNED_OUT=1`: start signed out on throwaway
    /// in-memory dependencies (no Keychain item, database or preferences of the real app are
    /// read or changed), with the introduction not yet seen. For UI tests of the first run that
    /// need no server. Ignored in release builds.
    static var signedOutPreview: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["COLOPHON_UITEST_SIGNED_OUT"] == "1"
        #else
        false
        #endif
    }

    /// Debug launch argument `-ColophonColorScheme dark|light`: forces the appearance (UI test
    /// screenshots in both). Ignored in release builds.
    static var forcedColorScheme: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "ColophonColorScheme")
        #else
        nil
        #endif
    }

    /// Debug launch argument `-ColophonAccessibilityText YES`: the largest accessibility text size
    /// (UI test screenshots; the simulator's own setting is shared with other runs). Ignored in
    /// release builds.
    static var forcesLargestText: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "ColophonAccessibilityText")
        #else
        false
        #endif
    }

    /// Launch environment `COLOPHON_UITEST_COVER=1`: the cover editor offers a generated test
    /// image as a source (UI tests cannot drive the photo picker or camera).
    static var offersTestCoverImage: Bool {
        ProcessInfo.processInfo.environment["COLOPHON_UITEST_COVER"] == "1"
    }

    /// Launch environment `COLOPHON_UITEST_METADATA=<json>`: metadata providers answer with these
    /// records (the server's search result format) instead of asking the server, so the fetch
    /// flow is deterministic in UI tests. Saving still goes to the server.
    static var stubbedMetadataResults: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["COLOPHON_UITEST_METADATA"]
        #else
        nil
        #endif
    }

    /// Launch environment `COLOPHON_UITEST_AUTOTAGS=<comma-separated tags>`: on-device auto-tagging
    /// reports available and returns these tags deterministically (the iOS Simulator cannot run the
    /// Apple Intelligence Neural Engine model). Debug builds only.
    static var stubbedAutoTags: [String]? {
        #if DEBUG
        guard let raw = ProcessInfo.processInfo.environment["COLOPHON_UITEST_AUTOTAGS"], !raw.isEmpty else {
            return nil
        }
        let tags = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return tags.isEmpty ? nil : tags
        #else
        nil
        #endif
    }

    /// Launch environment `COLOPHON_UITEST_READER_DEBUG=1`: the reader shows (invisibly, for
    /// UI tests) the saved Kobo span, chapter and percentage. Debug builds only.
    static var exposesReaderDebug: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["COLOPHON_UITEST_READER_DEBUG"] == "1"
        #else
        false
        #endif
    }

    /// Launch environment `COLOPHON_UITEST_READER_BOOK=<base64 of a book file>` with
    /// `COLOPHON_UITEST_READER_FORMAT=EPUB|PDF`: in the synthetic library, the reader opens that
    /// file at launch (reader tests without a server). Debug builds only.
    static var readerTestBook: (data: Data, format: String)? {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        guard syntheticBookCount > 0, let text = environment["COLOPHON_UITEST_READER_BOOK"],
              let data = Data(base64Encoded: text) else { return nil }
        return (data, environment["COLOPHON_UITEST_READER_FORMAT"] ?? "EPUB")
        #else
        nil
        #endif
    }

    /// Launch environment `COLOPHON_UITEST_UPLOAD=1`: Add Books offers a generated test EPUB
    /// (UI tests cannot drive the document picker). Debug builds only.
    static var offersTestUploadBook: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["COLOPHON_UITEST_UPLOAD"] == "1"
        #else
        false
        #endif
    }

    /// Launch environment `COLOPHON_UITEST_UNREACHABLE=1`: every request fails as if the server
    /// were down (the offline UI test, after a normal run has synced the library); also the launch
    /// argument `-ColophonUnreachable YES` (manual review). Debug builds only.
    static var simulatesUnreachableServer: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["COLOPHON_UITEST_UNREACHABLE"] == "1"
            || UserDefaults.standard.bool(forKey: "ColophonUnreachable")
        #else
        false
        #endif
    }

    /// Launch environment `COLOPHON_UITEST_SCAN=<barcode>` (or the launch argument
    /// `-ColophonSimulatedScan <barcode>`): the ISBN scanner offers "Simulate Scan", which
    /// delivers this payload as if the camera read it. The simulator has no camera. Debug only.
    static var simulatedScan: String? {
        #if DEBUG
        let value = ProcessInfo.processInfo.environment["COLOPHON_UITEST_SCAN"]
            ?? UserDefaults.standard.string(forKey: "ColophonSimulatedScan")
        return value.flatMap { $0.isEmpty ? nil : $0 }
        #else
        nil
        #endif
    }

    /// Launch environment `COLOPHON_UITEST_LEGACY_ACCOUNT=<json>`: after the reset, the account
    /// is stored exactly as Phases 0–6 stored it (one `serverURL`), so a UI test can launch
    /// through the migration. Debug builds only.
    static var legacyAccountJSON: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["COLOPHON_UITEST_LEGACY_ACCOUNT"].flatMap { $0.isEmpty ? nil : $0 }
        #else
        nil
        #endif
    }

    /// Launch environment `COLOPHON_UITEST_UNTESTED_VERSION=1` (or the launch argument
    /// `-ColophonUntestedVersion YES`): the app treats the server's version as untested even when
    /// it is the tested one, so the read-only state, Settings → Editing and the write self-check
    /// can be exercised against the test server (which runs the tested version). Every write-gate
    /// decision reads `ServerVersion.appCompatibility`. Debug builds only.
    static var treatsServerVersionAsUntested: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["COLOPHON_UITEST_UNTESTED_VERSION"] == "1"
            || UserDefaults.standard.bool(forKey: "ColophonUntestedVersion")
        #else
        false
        #endif
    }

    /// True inside unit-test runs (the app is the test host and must not start syncing).
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            && ProcessInfo.processInfo.environment["COLOPHON_UITEST_RESET"] == nil
    }
}

extension ServerVersion {
    /// The compatibility the app's write gate goes by: the version's own, except that the debug
    /// switch `AppConfiguration.treatsServerVersionAsUntested` makes the tested version untested.
    var appCompatibility: Compatibility {
        if compatibility == .tested, AppConfiguration.treatsServerVersionAsUntested { return .untested }
        return compatibility
    }
}
