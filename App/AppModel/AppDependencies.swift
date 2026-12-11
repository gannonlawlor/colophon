import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Nuke
import os
import UploadKit

/// The long-lived objects the app is built from. `live()` wires the real ones; tests pass
/// in-memory stores and a stub transport.
struct AppDependencies: Sendable {
    /// Where the account (including the password) is kept.
    let accountStore: any AccountStoring
    /// The local index.
    let libraryStore: LibraryStore
    /// One login guard for the whole app, persisted so relaunches cannot exceed the server's limit.
    let rateLimiter: LoginRateLimiter
    /// One transport (and so one cookie jar) shared by every client the app creates, so the
    /// session established by the connection screen carries over to the signed-in session.
    let transport: any HTTPTransport
    /// Certificates trusted on first use (live: `CertificatePins.shared`, also given to the
    /// transport); `nil` in tests that do not need it.
    var trust: CertificateTrustStore?
    /// Cover images: memory cache plus a disk cache (live) or memory only (tests).
    var coverPipeline: ImagePipeline = CoverLoader.makePipeline(diskCacheName: nil)
    /// Cover images from metadata providers' own hosts (never the user's server), behind the
    /// "Load Cover Previews from Providers" switch: memory cache (tests) or a disk cache (live).
    var providerImages = ProviderImageFetcher(diskCacheName: nil)
    /// `UserDefaults` suite for per-device browsing preferences (layout, sort, Recently Added
    /// visits); `nil` for the standard defaults.
    var preferencesSuite: String?
    /// Where bulk jobs are journaled (temporary for tests).
    var bulkJournalDirectory: URL = BulkJobCenter.defaultJournalDirectory()
    /// The local "Recent Sends" history file.
    var sendHistoryURL: URL = SendCenter.defaultHistoryURL()
    /// The uploads inbox shared with the share extension.
    var uploadInbox: UploadInbox = UploadSessions.inbox
    /// Replaces the live send calls (tests); `nil` uses the signed-in client.
    var sendService: (@Sendable (CWAClient) -> SendService)?
    /// What every client's requests report about the server's reachability (and the fail-fast
    /// switch while it is unavailable).
    var reachabilityReporter = ReachabilityReporter(simulatesUnreachableServer: AppConfiguration.simulatesUnreachableServer)
    /// Where "Keep Covers Offline" stores thumbnails.
    var offlineCoverRoot: URL = OfflineCoverStore.defaultRoot()
    /// Where downloaded books for the reader are kept.
    var bookFilesRoot: URL = BookFileStore.defaultRoot()
    /// Where MetricKit crash and hang reports are kept (the app's own container).
    var diagnosticReportsDirectory: URL = CrashReportStore.defaultDirectory()
    /// Subscribe to MetricKit at launch. Only the real app does: not unit-test hosts, not the
    /// synthetic library (like the Spotlight and widget writers).
    var subscribesToMetricKit = false

    /// The browsing preferences' defaults.
    var preferences: UserDefaults {
        preferencesSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    private static let logger = Logger(subsystem: "com.jackabee.colophon", category: "AppDependencies")

    /// Real dependencies: Keychain, App Group database and cookie storage, persisted login guard.
    static func live() throws -> AppDependencies {
        #if DEBUG
        if AppConfiguration.syntheticBookCount > 0 {
            return try synthetic(count: AppConfiguration.syntheticBookCount)
        }
        if AppConfiguration.signedOutPreview {
            return try signedOutPreview()
        }
        #endif
        let group = AppConfiguration.appGroup
        let databaseURL = try LibraryStore.defaultDatabaseURL(appGroupIdentifier: group)
        logger.info("Library database at \(databaseURL.path, privacy: .private)")
        let cookies = group.map(HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier:))
        let accountStore = KeychainAccountStore()
        ReinstallCleanup.run(defaults: .standard, libraryURL: databaseURL, accountStore: accountStore)
        var dependencies = AppDependencies(
            accountStore: accountStore,
            libraryStore: try LibraryStore(url: databaseURL),
            rateLimiter: LoginRateLimiter(store: UserDefaultsLoginAttemptStore(suiteName: group)),
            transport: URLSessionTransport(cookieStorage: cookies, trust: CertificatePins.shared),
            coverPipeline: CoverLoader.makePipeline(diskCacheName: "com.jackabee.colophon.covers")
        )
        dependencies.providerImages = ProviderImageFetcher(diskCacheName: "com.jackabee.colophon.providerCovers")
        dependencies.trust = CertificatePins.shared
        dependencies.subscribesToMetricKit = !AppConfiguration.isRunningUnitTests
        RetiredData.remove(defaults: dependencies.preferences)
        return dependencies
    }

    #if DEBUG
    /// Debug stress mode (`-ColophonSyntheticBooks 5000`): a fresh database of synthetic books in
    /// the temporary directory and an account for an unreachable local address, so every network
    /// call fails at once (also a quick way to see the offline behaviour). The real database,
    /// Keychain item and cover cache are not touched.
    static func synthetic(count: Int) throws -> AppDependencies {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SyntheticLibrary", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        let store = try LibraryStore(url: directory.appendingPathComponent("library.sqlite"))
        let clock = ContinuousClock()
        let start = clock.now
        try store.addSyntheticBooks(count: count)
        try store.setSyncDate(Date(), for: SyncStateKey.lastFullSync)
        logger.info("Synthetic library: \(count) books in \(clock.now - start, privacy: .public)")
        let account = StoredAccount(serverURL: "http://127.0.0.1:9", username: "synthetic", password: "synthetic", customHeaders: [])
        // Fresh preferences each launch, like the library: a UI test that switches tabs or
        // layouts on must not change the next run's starting point.
        let suite = "com.jackabee.colophon.synthetic"
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        var dependencies = AppDependencies(
            accountStore: InMemoryAccountStore(account),
            libraryStore: store,
            rateLimiter: LoginRateLimiter(),
            transport: URLSessionTransport(),
            coverPipeline: CoverLoader.makePipeline(diskCacheName: nil),
            preferencesSuite: suite
        )
        dependencies.bookFilesRoot = directory.appendingPathComponent("Books", isDirectory: true)
        dependencies.diagnosticReportsDirectory = directory.appendingPathComponent("Diagnostics", isDirectory: true)
        return dependencies
    }
    #endif

    #if DEBUG
    /// Debug first-run mode (`COLOPHON_UITEST_SIGNED_OUT=1`): signed out, on an empty temporary
    /// database, an in-memory account store and fresh preferences (so the introduction shows).
    /// Nothing of the real app's state is touched, and nothing is sent anywhere until the user
    /// tests or connects an address.
    static func signedOutPreview() throws -> AppDependencies {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SignedOutPreview", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "com.jackabee.colophon.signedOutPreview"
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        var dependencies = AppDependencies(
            accountStore: InMemoryAccountStore(),
            libraryStore: try LibraryStore(url: directory.appendingPathComponent("library.sqlite")),
            rateLimiter: LoginRateLimiter(),
            transport: URLSessionTransport(),
            coverPipeline: CoverLoader.makePipeline(diskCacheName: nil),
            preferencesSuite: suite
        )
        dependencies.bookFilesRoot = directory.appendingPathComponent("Books", isDirectory: true)
        dependencies.diagnosticReportsDirectory = directory.appendingPathComponent("Diagnostics", isDirectory: true)
        dependencies.bulkJournalDirectory = directory.appendingPathComponent("Bulk", isDirectory: true)
        dependencies.sendHistoryURL = directory.appendingPathComponent("sends.json")
        dependencies.offlineCoverRoot = directory.appendingPathComponent("Covers", isDirectory: true)
        return dependencies
    }
    #endif

    /// A client for a server with the given credential source, on the shared transport.
    func makeClient(configuration: ServerConfiguration, credentials: (any CredentialProvider)?,
                    signIn: SignInMethod = .password) -> CWAClient {
        makeClient(endpoint: ServerEndpoint(configuration), credentials: credentials, signIn: signIn)
    }

    /// A client whose address the connection coordinator can switch.
    func makeClient(endpoint: ServerEndpoint, credentials: (any CredentialProvider)?,
                    signIn: SignInMethod = .password) -> CWAClient {
        CWAClient(session: CWASession(
            endpoint: endpoint,
            transport: ReachabilityTransport(inner: transport, reporter: reachabilityReporter),
            credentialProvider: signIn == .password ? credentials : nil,
            rateLimiter: rateLimiter,
            basicPolicy: signIn.basicPolicy
        ))
    }
}
