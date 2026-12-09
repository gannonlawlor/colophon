import CWAClient
import Foundation
import LibraryStore
import os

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

    private static let logger = Logger(subsystem: "com.jackabee.colophon", category: "AppDependencies")

    /// Real dependencies: Keychain, App Group database and cookie storage, persisted login guard.
    static func live() throws -> AppDependencies {
        let group = AppConfiguration.appGroup
        let databaseURL = try LibraryStore.defaultDatabaseURL(appGroupIdentifier: group)
        logger.info("Library database at \(databaseURL.path, privacy: .public)")
        let cookies = group.map(HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier:))
        return AppDependencies(
            accountStore: KeychainAccountStore(),
            libraryStore: try LibraryStore(url: databaseURL),
            rateLimiter: LoginRateLimiter(store: UserDefaultsLoginAttemptStore(suiteName: group)),
            transport: URLSessionTransport(cookieStorage: cookies)
        )
    }

    /// A client for a server with the given credential source, on the shared transport.
    func makeClient(configuration: ServerConfiguration, credentials: any CredentialProvider) -> CWAClient {
        CWAClient(session: CWASession(
            configuration: configuration,
            transport: transport,
            credentialProvider: credentials,
            rateLimiter: rateLimiter
        ))
    }
}
