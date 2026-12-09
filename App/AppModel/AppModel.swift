import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Observation
import os

/// The signed-in account with the objects that serve it.
struct AccountSession {
    let account: StoredAccount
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
    /// Set when a launch-time problem should be shown on the connection screen.
    private(set) var startupMessage: String?

    let dependencies: AppDependencies
    var store: LibraryStore { dependencies.libraryStore }

    private var syncTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "AppModel")

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
    }

    // MARK: - Launch

    /// Restores the stored account, or shows the connection screen.
    func start(resetFirst: Bool = AppConfiguration.resetOnLaunch) async {
        guard route == .launching else { return }
        if resetFirst {
            await eraseLocalState()
        }
        let account: StoredAccount?
        do {
            account = try dependencies.accountStore.load()
        } catch {
            logger.error("Could not read the stored account: \(error.localizedDescription, privacy: .public)")
            startupMessage = "The saved sign-in could not be read. Please sign in again."
            account = nil
        }
        guard let account, let session = makeSession(for: account) else {
            route = .signedOut
            return
        }
        self.session = session
        let hasCompletedSync = (try? store.syncDate(SyncStateKey.lastFullSync)) != nil
        if hasCompletedSync {
            route = .main
            refreshServerInfo()
            syncOnForeground()
        } else {
            route = .initialSync
            startInitialSync()
        }
    }

    private func makeSession(for account: StoredAccount) -> AccountSession? {
        guard let configuration = try? ServerConfiguration(serverURL: account.serverURL, customHeaders: account.customHeaders) else {
            return nil
        }
        let client = dependencies.makeClient(
            configuration: configuration,
            credentials: StoredCredentialProvider(store: dependencies.accountStore)
        )
        return AccountSession(account: account, client: client, engine: SyncEngine(remote: client, store: store))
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
        guard let session = makeSession(for: account) else { return }
        self.session = session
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

    /// Pull-to-refresh / "Sync now": a full sync followed by shelves.
    func refresh() {
        guard !isSyncing else { return }
        runFullSync()
    }

    private func runFullSync() {
        guard let session else { return }
        syncActivity = .running(nil)
        let onProgress = progressHandler()
        syncTask = Task { [weak self] in
            do {
                _ = try await session.engine.fullSync(progress: onProgress)
                try await session.engine.syncShelves()
                self?.finishSync()
            } catch {
                self?.failSync(error)
            }
        }
    }

    /// On every foreground: a full sync when one is due (a day old or interrupted), otherwise a
    /// quick sync; then shelves.
    func syncOnForeground() {
        guard route == .main, let session, !isSyncing else { return }
        syncActivity = .running(nil)
        let onProgress = progressHandler()
        syncTask = Task { [weak self] in
            do {
                if try await session.engine.isFullSyncDue() {
                    _ = try await session.engine.fullSync(progress: onProgress)
                } else {
                    let quick = try await session.engine.quickSync()
                    if quick.needsFullSync || !quick.reachedKnownBook {
                        _ = try await session.engine.fullSync()
                    } else {
                        _ = try await session.engine.enrich()
                    }
                }
                try await session.engine.syncShelves()
                self?.finishSync()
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

    private func finishSync() {
        syncActivity = .idle
        if route == .initialSync { route = .main }
        if serverInfo == nil { refreshServerInfo() }
    }

    private func failSync(_ error: any Error) {
        if error is CancellationError { return }
        logger.error("Sync failed: \(error.localizedDescription, privacy: .public)")
        syncActivity = .failed(Self.message(for: error))
    }

    private func refreshServerInfo() {
        guard let session else { return }
        Task { [weak self] in
            let sample = try? await session.client.listBooks(offset: 0, limit: 1).books.first?.id
            if let info = try? await session.client.serverInfo(sampleBookID: sample) {
                self?.serverInfo = info
            }
        }
    }

    // MARK: - Sign out

    /// Logs out, forgets the account and erases the local library and cookies.
    func signOut() async {
        syncTask?.cancel()
        syncTask = nil
        if let session { await session.client.logout() }
        await eraseLocalState()
        session = nil
        serverInfo = nil
        syncActivity = .idle
        route = .signedOut
    }

    private func eraseLocalState() async {
        do { try dependencies.accountStore.delete() } catch {
            logger.error("Could not delete the stored account: \(error.localizedDescription, privacy: .public)")
        }
        do { try store.eraseAll() } catch {
            logger.error("Could not erase the library: \(error.localizedDescription, privacy: .public)")
        }
        await dependencies.transport.clearCookies()
    }

    // MARK: - Messages

    /// A user-facing sentence for an error.
    static func message(for error: any Error) -> String {
        if let error = error as? CWAError {
            switch error {
            case .network(let failure) where failure.isOffline:
                return "You appear to be offline. The library is still available."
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
