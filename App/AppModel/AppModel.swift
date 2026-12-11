import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Nuke
import Observation
import os
import UploadKit

/// The signed-in account with the objects that serve it.
struct AccountSession {
    var account: StoredAccount
    let client: CWAClient
    let engine: SyncEngine
}

/// What the sync machinery is doing, for display.
enum SyncActivity: Equatable {
    case idle
    case running(SyncProgress?)
    case failed(String)
}

/// Root state and dependency container: decides which screen shows, owns the session and runs
/// syncs. Views get it from the environment.
@MainActor
@Observable
final class AppModel {
    enum Route: Equatable {
        case launching
        case signedOut
        case initialSync
        case main
    }

    private(set) var route: Route = .launching
    private(set) var session: AccountSession?
    /// Server version and permissions; loaded at connection and refreshed on launch.
    private(set) var serverInfo: ServerInfo?
    private(set) var syncActivity: SyncActivity = .idle
    /// Why the last background details pass stopped early, if it did (`nil` when it finished).
    private(set) var detailsPause: DetailsPauseReason?
    /// When the last sync of any kind finished successfully.
    private(set) var lastSyncDate: Date?
    /// Set when a launch-time problem should be shown on the connection screen.
    private(set) var startupMessage: String?
    /// Loads covers for the signed-in session (`nil` when signed out); while the server is
    /// unavailable it prefers the offline thumbnails.
    var covers: CoverLoader? {
        guard var loader = coverLoader else { return nil }
        loader.serverUnavailable = !reachability.isAvailable
        return loader
    }
    private var coverLoader: CoverLoader?
    /// Read/archive and shelf changes with undo (`nil` when signed out).
    private(set) var actions: LibraryActions?
    /// What this account may set on shelves; loaded on demand (`loadShelfOptions`).
    private(set) var shelfOptions: ShelfFormOptions?

    let dependencies: AppDependencies
    /// Which needs-attention rules count (per device).
    let attention: AttentionSettings
    /// Bulk jobs (set up in `init`).
    private(set) var bulk: BulkJobCenter!
    /// Send To: account send settings, recent sends, following queued e-mails.
    let send: SendCenter
    /// Uploads from the app and the share extension (the App Group inbox).
    let uploads: UploadCenter
    /// Where the app is (sidebar, tabs, deep links).
    let navigator = AppNavigator()
    /// Whether the server can be reached (offline banner, disabled writes, recovery).
    let reachability: ServerReachability
    /// "Keep Covers Offline".
    let offlineCovers: OfflineCovers
    /// The only way images from metadata providers' hosts are loaded (Settings → Privacy).
    let providerImages: ProviderImageGate
    /// Which of the profile's addresses is used (failover between them).
    let connection: ConnectionCoordinator
    /// The in-app reader: downloaded books, positions, and position sync with the Kobo.
    let reading: ReadingCenter
    /// Stored MetricKit crash and hang reports (Settings → Diagnostics).
    let diagnosticReports: DiagnosticReports

    /// Why write controls are disabled right now (`nil` when they can be used): the server
    /// cannot be reached, or it runs a version Colophon has not been tested with and editing has
    /// not been turned on for it (`versionWriteBlockReason`). The one place write controls,
    /// intents and background writers ask.
    var writeBlockReason: String? { reachability.writeBlockReason ?? versionWriteBlockReason }

    /// The symbol shown next to `writeBlockReason`.
    var writeBlockSymbol: String { reachability.writeBlockReason != nil ? "wifi.slash" : "lock" }

    /// Why writes are off because of the server's version (`nil` when allowed, or signed out).
    /// Until the version is read, the version the capabilities were probed for is used; with
    /// neither, writes stay off.
    var versionWriteBlockReason: String? {
        guard let account = session?.account else { return nil }
        return account.versionWriteBlockReason(current: serverInfo?.version)
    }

    /// Whether the server runs a version Colophon has not been tested with (same major).
    var isUntestedServer: Bool { serverInfo?.version.appCompatibility == .untested }

    /// What the server offers, as probed for this profile (`.unknown` until probed).
    var capabilities: ServerCapabilities { session?.account.capabilities ?? .unknown }

    /// Whether the Server Administration screens are offered: admin accounts on a server with
    /// CWA's admin routes.
    var showsAdmin: Bool { serverInfo?.permissions.isAdmin == true && capabilities.cwaAdminRoutes != false }
    var store: LibraryStore { dependencies.libraryStore }
    var preferences: BrowsingPreferences { BrowsingPreferences(defaults: dependencies.preferences) }

    /// Which metadata providers Fetch Metadata asks, and in which order (per device, every book).
    var metadataProviders: MetadataProviderPreferences { MetadataProviderPreferences(defaults: dependencies.preferences) }

    /// Network actions for the book detail screen (`nil` when signed out).
    var detailActions: BookDetailActions? {
        session.map { BookDetailActions.live(client: $0.client, engine: $0.engine) }
    }

    /// The verified metadata save pipeline (`nil` when signed out).
    var editor: BookEditor? {
        session.map { BookEditor(remote: $0.client, store: store) }
    }

    /// Provider search and the pipeline for "Fetch Metadata" (`nil` when signed out).
    var metadataFetch: MetadataFetchService? {
        guard let session, let editor, capabilities.metadataProviders != false else { return nil }
        let live = MetadataFetchService.live(client: session.client, editor: editor)
        return AppConfiguration.stubbedMetadataResults.map(live.stubbingProviders(json:)) ?? live
    }

    /// On-device Apple Intelligence auto-tagging and verified save pipeline (`nil` when signed out).
    var autoTag: AutoTagService? {
        guard let editor else { return nil }
        let live = AutoTagService.live(editor: editor)
        #if DEBUG
        if let stub = AppConfiguration.stubbedAutoTags { return live.stubbing(tags: stub) }
        #endif
        return live
    }

    /// Verified shelf changes (`nil` when signed out).
    var shelfEditor: ShelfEditor? {
        session.map { ShelfEditor(remote: $0.client, store: store) }
    }

    /// Whether the account may edit metadata on this server; `true` while unknown (the server is
    /// the judge, and the editor shows its refusal). False without the edit role, or on a server
    /// without the single-field edit routes the editor is built on.
    var mayEditBooks: Bool { serverInfo?.permissions.canEdit != false && capabilities.singleFieldEdits != false }

    /// Whether this account may change a shelf's books, name or settings: its own private
    /// shelves always; public shelves only with the edit-shelves role. Magic shelves never.
    func mayModify(_ shelf: ShelfSummary) -> Bool {
        guard shelf.kind == .regular else { return false }
        return !shelf.isPublic || shelfOptions?.canEditPublicShelves != false
    }

    /// Reads the shelf form once per session to learn the shelf roles.
    func loadShelfOptions() async {
        guard shelfOptions == nil, let shelves = shelfEditor else { return }
        if let options = try? await shelves.formOptions() {
            shelfOptions = options
        }
    }

    /// Drops cached covers of a book at every resolution for an old modification time.
    func invalidateCovers(bookID: Int, lastModified: Date?) {
        guard let host = session?.client.configuration.baseURL.host() else { return }
        for resolution in CoverResolution.allCases {
            let key = CoverLoader.cacheKey(host: host, bookID: bookID, resolution: resolution, lastModified: lastModified)
            dependencies.coverPipeline.cache.removeCachedImage(for: ImageRequest(id: key, data: { Data() }))
            dependencies.coverPipeline.cache.removeCachedData(for: ImageRequest(id: key, data: { Data() }))
        }
    }

    /// Gives Recently Added or Shelves a tab of its own, or takes it away (Settings → Tab Bar).
    func setTab(_ tab: AppNavigator.Tab, shown: Bool) {
        switch tab {
        case .recentlyAdded:
            preferences.showsRecentlyAddedTab = shown
            navigator.showsRecentlyAddedTab = shown
        case .shelves:
            preferences.showsShelvesTab = shown
            navigator.showsShelvesTab = shown
        case .library, .settings:
            break
        }
    }

    private var syncTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "AppModel")

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        let browsing = BrowsingPreferences(defaults: dependencies.preferences)
        navigator.showsRecentlyAddedTab = browsing.showsRecentlyAddedTab
        navigator.showsShelvesTab = browsing.showsShelvesTab
        self.attention = AttentionSettings(defaults: dependencies.preferences)
        self.send = SendCenter(historyURL: dependencies.sendHistoryURL)
        self.uploads = UploadCenter(inbox: dependencies.uploadInbox)
        self.reachability = ServerReachability(reporter: dependencies.reachabilityReporter)
        self.providerImages = ProviderImageGate(fetcher: dependencies.providerImages, defaults: dependencies.preferences)
        self.offlineCovers = OfflineCovers(store: OfflineCoverStore(root: dependencies.offlineCoverRoot),
                                           defaults: dependencies.preferences, pipeline: dependencies.coverPipeline)
        self.connection = ConnectionCoordinator(
            transport: dependencies.transport, rateLimiter: dependencies.rateLimiter,
            credentials: StoredCredentialProvider(store: dependencies.accountStore),
            sharedDefaults: AppConfiguration.appGroup.flatMap(UserDefaults.init(suiteName:))
        )
        self.reading = ReadingCenter(store: dependencies.libraryStore, files: BookFileStore(root: dependencies.bookFilesRoot),
                                     defaults: dependencies.preferences)
        self.diagnosticReports = DiagnosticReports(store: CrashReportStore(directory: dependencies.diagnosticReportsDirectory))
        if dependencies.subscribesToMetricKit { diagnosticReports.subscribe() }
        self.bulk = BulkJobCenter(journal: BulkJobJournal(directory: dependencies.bulkJournalDirectory),
                                  makeOperation: BulkJobCenter.operations(app: self))
        let reachability = self.reachability
        let connection = self.connection
        reachability.onPathChange = { connection.pathChanged() }
        bulk.isServerAvailable = { reachability.isAvailable }
        uploads.isServerAvailable = { reachability.isAvailable }
        reading.isServerAvailable = { reachability.isAvailable }
        // Writers that start without a control the user pressed check the version gate too.
        bulk.writeBlockReason = { [weak self] in self?.versionWriteBlockReason }
        uploads.mayUpload = { [weak self] in self?.versionWriteBlockReason == nil }
        reading.mayWrite = { [weak self] in self?.versionWriteBlockReason == nil }
        reachability.onRecovered = { [weak self] in self?.serverRecovered() }
        connection.expectedVersion = { [weak self] in self?.serverInfo?.version }
        connection.knownBooks = { [weak self] in
            guard let map = try? self?.store.bookIDsByUUID() else { return [:] }
            return Dictionary(map.prefix(200).map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        }
        connection.onAccountChanged = { [weak self] account in self?.keepAccount(account) }
        connection.onSignInNeeded = { [weak self] address in self?.askForWebSignIn(at: address) }
        connection.onSwitch = { [weak self] _ in self?.addressSwitched() }
        dependencies.reachabilityReporter.setProxyErrorHandler { [weak connection] in
            Task { @MainActor in connection?.activeAddressAnsweredWithProxyError() }
        }
    }

    /// Another address took over (most often because a sync failed at the active one, which is
    /// what started the round): catch up there once the failing sync has ended. The reachability
    /// machine announces no recovery here, as the server was never declared unavailable (seen
    /// with a password profile behind an HTTP Basic proxy that stopped).
    private func addressSwitched() {
        guard route == .main, session != nil else { return }
        if isSyncing, let running = syncTask {
            Task { [weak self] in
                await running.value
                self?.serverRecovered()
            }
        } else {
            serverRecovered()
        }
    }

    /// The server answered again after being unavailable: catch up and continue paused work.
    private func serverRecovered() {
        guard route == .main, session != nil else { return }
        if !isSyncing { startQuickSync() }
        uploads.resumeWaiting()
        offlineCovers.resumeIfNeeded()
        if serverInfo == nil { refreshServerInfo() }
        Task { await reading.flushPending() }
    }

    // MARK: - Launch

    /// Restores the stored account, or shows the connection screen.
    func start(resetFirst: Bool = AppConfiguration.resetOnLaunch) async {
        guard route == .launching else { return }
        if !AppConfiguration.isRunningUnitTests { reachability.startMonitoringPath() }
        if resetFirst {
            await eraseLocalState()
        }
        #if DEBUG
        if let legacy = AppConfiguration.legacyAccountJSON, let keychain = dependencies.accountStore as? KeychainAccountStore {
            do { try keychain.saveRaw(Data(legacy.utf8)) } catch {
                logger.error("Could not store the legacy test account: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            }
        }
        #endif
        bulk.loadJournal()
        let account: StoredAccount?
        var accountUnreadable = false
        do {
            account = try dependencies.accountStore.load()
        } catch {
            accountUnreadable = true
            logger.error("Could not read the stored account: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            startupMessage = "The saved sign-in could not be read. Please sign in again."
            account = nil
        }
        guard let account, let session = makeSession(for: account) else {
            if account == nil, !accountUnreadable {
                // No profile: certificates trusted during a sign-in that was given up go too.
                dependencies.trust?.forgetAll()
            }
            route = .signedOut
            return
        }
        await restoreBrowserCookies(account)
        adopt(session)
        let hasCompletedSync = (try? store.syncDate(SyncStateKey.lastFullSync)) != nil
        route = hasCompletedSync ? .main : .initialSync
        if connection.hasAlternatives {
            // Choose the address first (quick probes in parallel), so the first requests do not
            // wait for one that does not answer on this network.
            await connection.evaluate()
        }
        if hasCompletedSync {
            refreshServerInfo()
            syncOnForeground()
        } else {
            startInitialSync()
        }
    }

    private func adopt(_ session: AccountSession) {
        self.session = session
        coverLoader = CoverLoader(client: session.client, pipeline: dependencies.coverPipeline, offline: offlineCovers.store,
                                  cacheHost: session.account.cacheHost)
        let client = session.client
        let connection = self.connection
        reachability.probe = {
            // With several addresses the probe is a failover round: any address that answers will do.
            connection.hasAlternatives ? await connection.probeForReachability() : await client.probeReachability()
        }
        reachability.checkLocalNetwork = {
            await LocalNetworkAccess.check(client.session.endpoint.configuration.baseURL)
        }
        reachability.serverMayBeLocal = {
            LocalNetworkAccess.mayBeLocal(host: client.session.endpoint.configuration.baseURL.host() ?? "")
        }
        let reachability = self.reachability
        offlineCovers.reset(client: client, library: store, cacheHost: session.account.cacheHost, mayUseNetwork: { [weak self] in
            guard let self else { return false }
            return reachability.isAvailable && (reachability.isOnUnmeteredNetwork || self.offlineCovers.allowCellular)
        })
        actions = LibraryActions(store: store, performer: .live(
            editor: BookEditor(remote: session.client, store: store),
            shelves: ShelfEditor(remote: session.client, store: store)
        ))
        shelfOptions = nil
        send.reset(service: dependencies.sendService?(session.client) ?? .live(client: session.client),
                   user: session.account.username, store: store)
        uploads.reset(client: session.client, store: store, sync: { [weak self] in await self?.syncNow() })
        reading.reset(
            service: .live(client: session.client),
            loadToken: { [weak self] in self?.session?.account.koboToken },
            saveToken: { [weak self] token in
                guard let self, var account = self.session?.account, account.koboToken != token else { return }
                account.koboToken = token
                self.keepAccount(account)
            }
        )
        lastSyncDate = Self.lastSyncDate(in: store)
    }

    private static func lastSyncDate(in store: LibraryStore) -> Date? {
        [SyncStateKey.lastFullSync, SyncStateKey.lastQuickSync, SyncStateKey.lastShelvesSync]
            .compactMap { try? store.syncDate($0) }
            .max()
    }

    private func makeSession(for account: StoredAccount) -> AccountSession? {
        guard let endpoint = try? connection.makeEndpoint(for: account) else { return nil }
        let client = dependencies.makeClient(
            endpoint: endpoint,
            credentials: StoredCredentialProvider(store: dependencies.accountStore),
            signIn: account.signIn
        )
        // Capabilities probed earlier for this profile apply from the first request.
        client.capabilities = account.capabilities ?? .unknown
        return AccountSession(account: account, client: client, engine: SyncEngine(remote: client, store: store))
    }

    /// Puts back the cookies of a web-page sign-in that the cookie storage dropped when the app
    /// ended (cookies without an expiry date). Cookies the server has replaced since are kept.
    private func restoreBrowserCookies(_ account: StoredAccount) async {
        guard account.signIn == .browser else { return }
        let transport = dependencies.transport
        var missing: [HTTPCookie] = []
        for cookie in account.browserCookies.compactMap(\.cookie) {
            let host = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            let present = await transport.cookies(forHost: host)
            if !present.contains(where: { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }) {
                missing.append(cookie)
            }
        }
        if !missing.isEmpty { await transport.addCookies(missing) }
    }

    /// Stores a changed profile (addresses edited, an address verified) and follows it.
    func keepAccount(_ account: StoredAccount) {
        do { try dependencies.accountStore.save(account) } catch {
            logger.error("Could not store the account: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
        guard var session else { return }
        session.account = account
        self.session = session
        if let endpoint = connection.endpoint, connection.account != account {
            connection.adopt(account, endpoint: endpoint)
        }
    }

    /// Pins are kept only for the stored profile's addresses (with their gateways' sign-in hosts):
    /// one removed in Settings, or one tried and given up during sign-in, loses its pin
    /// (connecting to it again asks again).
    private func forgetCertificatePins(except account: StoredAccount) {
        dependencies.trust?.forgetAll(except: account.addresses.flatMap(\.certificateURLs))
    }

    /// Settings → Offline → Clear Caches: the server's cover caches and the provider cover previews.
    func clearCoverCaches() {
        offlineCovers.clearCaches()
        providerImages.removeAll()
    }

    /// The addresses were edited (Settings): keep them and choose again.
    func updateAddresses(_ addresses: [ServerAddress]) async {
        guard var account = session?.account, !addresses.isEmpty else { return }
        account.addresses = addresses
        account.verifiedAddressIDs.formIntersection(Set(addresses.map(\.id)))
        keepAccount(account)
        forgetCertificatePins(except: account)
        await connection.evaluate()
    }

    // MARK: - Connection

    /// A client for the connection screen, using the typed credentials and the shared cookie jar.
    func makeConnectionClient(configuration: ServerConfiguration, credentials: Credentials) -> CWAClient {
        dependencies.makeClient(configuration: configuration, credentials: StaticCredentialProvider(credentials))
    }

    /// Stores the validated account and starts the first sync. The connection screen has already
    /// logged in on the shared transport, so the new session reuses those cookies.
    func completeConnection(account: StoredAccount, serverInfo: ServerInfo) throws {
        try dependencies.accountStore.save(account)
        forgetCertificatePins(except: account)
        guard let session = makeSession(for: account) else { return }
        adopt(session)
        self.serverInfo = serverInfo
        startupMessage = nil
        route = .initialSync
        startInitialSync()
    }

    // MARK: - Sync

    /// First full sync after sign-in. The library opens as soon as the listing pass is stored;
    /// enrichment and shelves continue in the background.
    func startInitialSync() {
        syncTask?.cancel()
        runFullSync()
    }

    /// "Sync now" in Settings: a full sync followed by shelves.
    func refresh() {
        guard !isSyncing else { return }
        runFullSync()
    }

    /// Listing and formats, then shelves, Spotlight and the widget, and only then the details
    /// pass (one request per book; on a large library it runs for many minutes: docs/PERFORMANCE.md).
    private func runFullSync() {
        guard let session else { return }
        syncActivity = .running(nil)
        let onProgress = progressHandler()
        let shouldContinue = detailsGate()
        syncTask = Task { [weak self] in
            do {
                _ = try await session.engine.fullSync(includeDetails: false, progress: onProgress)
                try await session.engine.syncShelves()
                self?.finishCheapPasses()
                do {
                    let details = try await session.engine.refreshDetails(shouldContinue: shouldContinue, progress: onProgress)
                    self?.finishSync(detailsPaused: details.detailsPaused)
                } catch {
                    self?.detailsPassStopped(error)
                }
            } catch {
                self?.failSync(error)
            }
        }
    }

    /// Asked before each details request: stop in Low Power Mode or Low Data Mode. What was
    /// fetched stays; the next sync continues.
    private func detailsGate() -> @Sendable () -> Bool {
        let lowData = reachability.lowDataMode
        return { DetailsPauseReason.current(lowDataMode: lowData.withLock { $0 }) == nil }
    }

    /// On every foreground: a full sync when one is due (a day old or interrupted), otherwise a
    /// quick sync; then shelves.
    func syncOnForeground() {
        if route == .main {
            bulk.showPendingReport()
            send.follow()
            uploads.reload()
            Task { await reading.flushPending() }
        }
        guard route == .main, session != nil, !isSyncing else { return }
        if !reachability.isAvailable {
            // Ask /health instead (never a login); recovery starts the sync.
            reachability.retry()
            return
        }
        startQuickSync()
        offlineCovers.resumeIfNeeded()
    }

    /// Pull to refresh: the foreground sync (quick unless a full one is due), awaited so the
    /// refresh indicator stays until it ends. Joins a sync that is already running.
    func syncNow() async {
        if isSyncing, let syncTask {
            await syncTask.value
            return
        }
        guard route == .main, session != nil else { return }
        startQuickSync()
        await syncTask?.value
    }

    private func startQuickSync() {
        guard let session else { return }
        syncActivity = .running(nil)
        let onProgress = progressHandler()
        let shouldContinue = detailsGate()
        syncTask = Task { [weak self] in
            do {
                var full = try await session.engine.isFullSyncDue()
                if full {
                    _ = try await session.engine.fullSync(includeDetails: false, progress: onProgress)
                } else {
                    let quick = try await session.engine.quickSync()
                    if quick.needsFullSync || !quick.reachedKnownBook {
                        full = true
                        _ = try await session.engine.fullSync(includeDetails: false, progress: onProgress)
                    }
                }
                try await session.engine.syncShelves()
                self?.finishCheapPasses()
                // After a full sync: missing, stale and this sync's share of due details. After a
                // quick sync: whatever an earlier pass left (interrupted, paused, new books).
                do {
                    let details = full
                        ? try await session.engine.refreshDetails(shouldContinue: shouldContinue, progress: onProgress)
                        : try await session.engine.enrich(shouldContinue: shouldContinue, progress: onProgress)
                    self?.finishSync(detailsPaused: details.detailsPaused)
                } catch {
                    self?.detailsPassStopped(error)
                }
            } catch {
                self?.failSync(error)
            }
        }
    }

    var isSyncing: Bool {
        if case .running = syncActivity { return true }
        return false
    }

    /// A progress callback for the sync engine that hops to the main actor.
    private func progressHandler() -> @Sendable (SyncProgress) -> Void {
        { [weak self] progress in
            let model = self
            Task { @MainActor in model?.report(progress) }
        }
    }

    private func report(_ progress: SyncProgress) {
        guard isSyncing else { return }
        syncActivity = .running(progress)
        if route == .initialSync, progress.phase != .listing {
            route = .main
        }
    }

    /// Listing, formats and shelves are stored: what depends on them need not wait for the
    /// details pass (Spotlight, the widget, the wishlist, custom column definitions).
    private func finishCheapPasses() {
        lastSyncDate = Self.lastSyncDate(in: store)
        if route == .initialSync { route = .main }
        discoverCustomColumnsIfNeeded()
        updateWishlist()
        updateSystemIntegration()
    }

    private func finishSync(detailsPaused: Bool = false) {
        syncActivity = .idle
        detailsPause = detailsPaused ? DetailsPauseReason.current(lowDataMode: reachability.lowDataMode.withLock { $0 }) ?? .interrupted : nil
        lastSyncDate = Self.lastSyncDate(in: store)
        offlineCovers.resumeIfNeeded()
        if route == .initialSync { route = .main }
        if serverInfo == nil { refreshServerInfo() } else { probeCapabilitiesIfNeeded() }
        discoverCustomColumnsIfNeeded()
        updateWishlist()
        updateSystemIntegration()
    }

    /// A fresh model for the ISBN scan sheet.
    func makeISBNLookupModel() -> ISBNLookupModel {
        ISBNLookupModel(service: .live(store: store, fetch: metadataFetch, providers: metadataProviders))
    }

    /// Wanted wishlist items whose book is now in the library become acquired.
    private func updateWishlist() {
        let store = self.store
        Task.detached { [logger] in
            do {
                let marked = try store.updateWishlistAcquisitions()
                if !marked.isEmpty { logger.notice("Wishlist: \(marked.count) item(s) now in the library") }
            } catch {
                logger.error("Wishlist update failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            }
        }
    }

    /// The admin panel's model (admin accounts; `nil` when signed out or without CWA's admin routes).
    func makeAdminModel() -> AdminModel? {
        guard let session, capabilities.cwaAdminRoutes != false else { return nil }
        return AdminModel(service: .live(client: session.client), store: store, defaults: dependencies.preferences)
    }

    /// Custom column definitions come from a book's edit form (edit role only). Reads one form
    /// when some book has a value in a column the stored definitions do not know.
    private func discoverCustomColumnsIfNeeded() {
        guard let session, serverInfo?.permissions.canEdit == true, !reachability.availability.isUnavailable else { return }
        let store = self.store
        guard let inUse = try? store.customColumnKeysInUse(), !inUse.isEmpty,
              let known = try? Set(store.customColumnDefinitions().map(\.key)), !inUse.isSubset(of: known)
        else { return }
        Task { [logger] in
            do {
                let sample = try store.bookIDs(matching: BookQuery()).first
                guard let bookID = sample else { return }
                try session.engine.apply(editForm: try await session.client.editForm(bookID: bookID))
            } catch {
                logger.notice("Custom column definitions not read: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            }
        }
    }

    /// The details pass failed after everything the library screens show was stored. What it
    /// fetched is kept and the next sync continues (an app suspended mid-pass loses its requests),
    /// so it reads as a pause, not a failed sync. A sign-in problem still fails the sync, so the
    /// usual sign-in handling runs.
    private func detailsPassStopped(_ error: any Error) {
        if error is CancellationError { return }
        if case CWAError.unauthorized = error {
            failSync(error)
            return
        }
        logger.notice("Details pass stopped: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        finishSync(detailsPaused: true)
    }

    private func failSync(_ error: any Error) {
        if error is CancellationError { return }
        logger.error("Sync failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        noteSignInProblem(error)
        syncActivity = .failed(Self.message(for: error))
    }

    // MARK: - Web sign-in sessions

    /// A web-page sign-in's session ended (or its gateway's did): there is no password to sign in
    /// again with, so the user is asked to (MainTabView shows the sign-in sheet).
    var needsWebSignIn = false
    /// Why the last renewal was refused, shown in the sheet.
    private(set) var webSignInMessage: String?

    /// Call with any error from a server request: an ended session of a web-page sign-in asks
    /// the user to sign in again.
    func noteSignInProblem(_ error: any Error) {
        guard case CWAError.unauthorized = error, session?.account.signIn == .browser else { return }
        needsWebSignIn = true
    }

    /// The configuration the sign-in sheet opens: the address in use, or another address that
    /// answers while it does not and needs its own sign-in (a web session belongs to one host).
    var webSignInConfiguration: ServerConfiguration? {
        if let address = connection.signInAddress, let configuration = try? address.configuration() {
            return configuration
        }
        return session?.client.configuration
    }

    /// The address in use does not answer, another one does but has no session: ask the user to
    /// sign in there. It is checked to lead to the same library before it is used.
    private func askForWebSignIn(at address: ServerAddress) {
        guard session?.account.signIn == .browser, !needsWebSignIn else { return }
        webSignInMessage = "\(connection.activeAddress?.displayName ?? "The address in use") doesn’t answer. \(address.displayName) does, but a web sign-in belongs to one address: sign in on the page below to use it."
        needsWebSignIn = true
    }

    /// Keeps the cookies of a renewed web sign-in and syncs. Refuses another account's session.
    func renewWebSession(_ result: BrowserSignInResult) async {
        guard let session else { return }
        var account = session.account
        guard result.username.caseInsensitiveCompare(account.username) == .orderedSame else {
            webSignInMessage = "That page signed in as \(result.username), not \(account.username). Sign in with the same account, or sign out in Settings to switch accounts."
            needsWebSignIn = true
            return
        }
        await session.client.session.adoptCookies(result.cookies)
        // Cookies of the profile's other addresses (another host) stay for the next relaunch.
        let renewed = result.cookies.map(StoredCookie.init)
        account.browserCookies = account.browserCookies.filter { old in
            !renewed.contains { $0.name == old.name && $0.domain == old.domain && $0.path == old.path }
        } + renewed
        let signedInAt = connection.signInAddress
        if !result.trustedSignInHosts.isEmpty,
           let id = signedInAt?.id ?? session.client.session.endpoint.activeAddressID ?? account.addresses.first?.id,
           let index = account.addresses.firstIndex(where: { $0.id == id }) {
            account.addresses[index].rememberSignInHosts(result.trustedSignInHosts)
        }
        keepAccount(account)
        webSignInMessage = nil
        needsWebSignIn = false
        if signedInAt != nil {
            // Another address: check it leads to this library, then use it.
            await connection.evaluate()
        }
        if !isSyncing { startQuickSync() }
    }

    private func refreshServerInfo() {
        guard let session else { return }
        Task { [weak self] in
            let sample = try? await session.client.listBooks(offset: 0, limit: 1).books.first?.id
            if let info = try? await session.client.serverInfo(sampleBookID: sample) {
                self?.serverInfo = info
                self?.discoverCustomColumnsIfNeeded()
                self?.probeCapabilitiesIfNeeded()
            }
        }
    }

    // MARK: - Capabilities and editing on untested versions

    private var capabilityProbe: Task<Void, Never>?
    /// Set while `signOut` runs: no probe starts or stores its result then.
    private var isSigningOut = false

    /// Probes what the server offers when this profile has no capabilities for the server's
    /// current version (first sign-in, a server update, or an earlier probe that could not tell).
    /// Read-only, and it reuses the session (no login of its own).
    func probeCapabilitiesIfNeeded() {
        guard !isSigningOut, let session, let info = serverInfo, capabilityProbe == nil, !reachability.availability.isUnavailable else { return }
        if let stored = session.account.capabilities, !stored.needsProbe(for: info.version) { return }
        let client = session.client
        let store = self.store
        capabilityProbe = Task { [weak self] in
            let sample = (try? store.bookIDs(matching: BookQuery()).first).flatMap { $0 }
                .flatMap { try? store.books(ids: [$0]).first?.uuid }
            let found = try? await client.probeCapabilities(version: info.version, permissions: info.permissions, sampleBookUUID: sample)
            guard let self else { return }
            self.capabilityProbe = nil
            guard !Task.isCancelled, !self.isSigningOut, let found, var account = self.session?.account,
                  self.session?.client.session === client.session else { return }
            account.capabilities = found
            client.capabilities = found
            self.keepAccount(account)
            self.logger.notice("Server capabilities probed for CWA \(info.version.description, privacy: .public) (complete: \(found.isComplete))")
        }
    }

    /// The book and the plain-language description of the write self-check (`nil` for an empty library).
    func writeSelfCheckPlan() -> WriteSelfCheck.Plan? {
        WriteSelfCheck.chooseBook(in: store)
    }

    /// Runs the write self-check and, when it passes on an untested version, turns editing on
    /// for exactly that version (stored with the profile; a changed version asks again).
    func turnOnEditing(_ plan: WriteSelfCheck.Plan) async -> WriteSelfCheck.Outcome {
        guard let session, let info = serverInfo else {
            return .failed("Colophon hasn’t read the server’s version yet. Try again in a moment.")
        }
        if let reason = reachability.writeBlockReason { return .failed(reason) }
        guard info.version.appCompatibility == .untested else {
            return .failed("Editing can only be turned on for a CWA \(ServerVersion.tested.major).x server.")
        }
        guard info.permissions.canEdit, capabilities.singleFieldEdits != false else {
            return .failed("The check needs an account with the edit permission on a server with CWA’s edit routes. This account or server has neither, so editing can’t be turned on.")
        }
        let outcome = await WriteSelfCheck(remote: session.client).run(plan)
        // The book's modification time changed: store the server's state of it.
        _ = try? await BookEditor(remote: session.client, store: store).load(bookID: plan.bookID, titleHints: [plan.title])
        if outcome.passed, var account = self.session?.account {
            account.writeAccess = WriteAccessGrant(version: info.version.description, checkedBookID: plan.bookID)
            keepAccount(account)
            logger.notice("Editing turned on for CWA \(info.version.description, privacy: .public)")
        }
        return outcome
    }

    /// Turns editing off again for an untested version.
    func turnOffEditing() {
        guard var account = session?.account, account.writeAccess != nil else { return }
        account.writeAccess = nil
        keepAccount(account)
    }

    // MARK: - Sign out

    /// Logs out, forgets the account and erases the local library and cookies.
    func signOut() async {
        syncTask?.cancel()
        syncTask = nil
        // A probe finishing during the awaits below would store the account again after it was
        // deleted (seen as a flaky AppModelTests.connectSyncAndSignOut).
        isSigningOut = true
        defer { isSigningOut = false }
        capabilityProbe?.cancel()
        capabilityProbe = nil
        if let session { await session.client.logout() }
        await eraseLocalState()
        session = nil
        coverLoader = nil
        actions = nil
        reachability.probe = nil
        reachability.checkLocalNetwork = nil
        reachability.serverMayBeLocal = nil
        reachability.reset()
        connection.reset()
        offlineCovers.reset(client: nil, library: nil, mayUseNetwork: { false })
        shelfOptions = nil
        send.reset(service: nil, user: "", store: nil)
        uploads.reset(client: nil, store: nil, sync: nil)
        reading.reset(service: nil, loadToken: { nil }, saveToken: { _ in })
        lastSyncDate = nil
        serverInfo = nil
        capabilityProbe?.cancel()
        capabilityProbe = nil
        syncActivity = .idle
        route = .signedOut
    }

    private func eraseLocalState() async {
        // The trusted certificates go with the profile (after the logout above, which may still
        // need them): without a profile no pin is kept, so no host name stays behind and signing
        // in again shows the certificate and asks again. Shared through the App Group, so the
        // share extension and background uploads stop trusting them too.
        dependencies.trust?.forgetAll()
        do { try dependencies.accountStore.delete() } catch {
            logger.error("Could not delete the stored account: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
        do { try store.eraseAll() } catch {
            logger.error("Could not erase the library: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
        await dependencies.transport.clearCookies()
        dependencies.coverPipeline.cache.removeAll()
        providerImages.removeAll()
        offlineCovers.store.removeAll()
        offlineCovers.turnOff()
        reading.files.removeAll()
        bulk.eraseJournal()
        BrowsingPreferences(defaults: dependencies.preferences).resetForSignOut()
        dependencies.preferences.removeObject(forKey: DismissedDuplicates.key)
        await clearSystemIntegration()
        navigator.open(.library)
    }

    // MARK: - Messages

    /// A user-facing sentence for an error.
    static func message(for error: any Error) -> String {
        if let error = error as? CWAError {
            switch error {
            case .network(let failure) where failure.isOffline:
                return "You appear to be offline. The library is still available."
            case .network(let failure) where failure.code == URLError.cannotConnectToHost.rawValue
                || failure.code == URLError.timedOut.rawValue || failure.code == URLError.cannotFindHost.rawValue:
                return "The server could not be reached. The library is still available."
            default:
                return error.localizedDescription
            }
        }
        if let error = error as? SyncError, error == .alreadyRunning {
            return "A sync is already running."
        }
        return error.localizedDescription
    }
}
