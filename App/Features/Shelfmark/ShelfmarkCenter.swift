#if SHELFMARK
import CWAClient
import Foundation
import LibraryStore
import Observation
import os

/// The Shelfmark connection and everything that hangs off it: the client, what the account may
/// do, downloads, the hand-off into the library, and searches other screens ask for. Owned by
/// `AppModel`; every Shelfmark screen reads it from there. No connection, no Shelfmark UI.
@MainActor
@Observable
final class ShelfmarkCenter {
    enum State: Equatable {
        case disconnected
        case connecting
        case connected
        /// Configured, but the last attempt failed (the message says why). The UI stays and
        /// offers a retry.
        case unavailable(String)
    }

    private(set) var connection: StoredShelfmarkConnection?
    private(set) var client: ShelfmarkClient?
    private(set) var info: ShelfmarkAccountInfo?
    private(set) var state: State = .disconnected
    /// A search another screen asked for (wishlist, scan, intent, link, series); the search
    /// screen takes it.
    var pendingSearch: ShelfmarkSearchRequest?

    let preferences: ShelfmarkPreferences
    let downloads: ShelfmarkDownloadsModel
    let handoff: ShelfmarkHandoff

    /// Shelfmark screens and actions show only when a connection is configured.
    var isConfigured: Bool { connection != nil }
    var capabilities: ShelfmarkCapabilities? { info?.capabilities }

    private let store: any ShelfmarkConnectionStoring
    private let makeTransport: @Sendable () -> any ShelfmarkTransport
    /// The library (CWA) account's credentials when it has a stored password, for
    /// "My Library Sign-In". Read each time a client is made; never stored in the Shelfmark item.
    var libraryCredentials: @MainActor () -> Credentials? = { nil }
    private let navigator: AppNavigator
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "Shelfmark")

    init(store: any ShelfmarkConnectionStoring, makeTransport: @escaping @Sendable () -> any ShelfmarkTransport,
         navigator: AppNavigator, defaults: UserDefaults, bridge: any ShelfmarkLibraryBridge,
         clock: any ShelfmarkClock = ShelfmarkSystemClock()) {
        self.store = store
        self.makeTransport = makeTransport
        self.navigator = navigator
        self.preferences = ShelfmarkPreferences(defaults: defaults)
        self.handoff = ShelfmarkHandoff(bridge: bridge, navigator: navigator, clock: clock, defaults: defaults)
        self.downloads = ShelfmarkDownloadsModel(defaults: defaults, clock: clock)
        let handoff = self.handoff
        downloads.onEvent = { event, watched in handoff.handle(event, for: watched) }
    }

    /// A client for the connection screen (not stored until saved).
    func makeClient(for connection: StoredShelfmarkConnection) throws -> ShelfmarkClient {
        ShelfmarkClient(configuration: try connection.configuration(libraryCredentials: libraryCredentials()),
                        transport: makeTransport())
    }

    /// The server's `auth_mode` from the unauthenticated `/api/auth/check`, for the connection
    /// screen's advice; `nil` when the address is not usable or does not answer as Shelfmark.
    func detectAuthMode(serverURL: String, headers: [CustomHeader]) async -> ShelfmarkAuthMode? {
        var map: [String: String] = [:]
        for header in headers where !header.name.trimmingCharacters(in: .whitespaces).isEmpty {
            map[header.name.trimmingCharacters(in: .whitespaces)] = header.value
        }
        guard let configuration = try? ShelfmarkConfiguration(serverURL: serverURL, auth: .none, customHeaders: map,
                                                              userAgent: "Colophon", timeout: 8)
        else { return nil }
        let client = ShelfmarkClient(configuration: configuration, transport: makeTransport())
        return try? await client.authCheck().authMode
    }

    /// The library account's password changed (signed in again): a connection that uses it gets a
    /// new client (and so a new Shelfmark session) with the new password.
    func libraryCredentialsChanged() {
        guard let connection, connection.method == .libraryAccount else { return }
        let old = client
        do {
            let client = try makeClient(for: connection)
            self.client = client
            downloads.client = client
            Task { await refresh() }
        } catch {
            client = nil
            state = .unavailable(Self.message(for: error))
        }
        Task { await old?.signOut() }
    }

    /// Restores the stored connection and validates it in the background (launch, sign-in).
    func start() {
        let stored: StoredShelfmarkConnection?
        do {
            stored = try store.load()
        } catch {
            logger.error("Could not read the Shelfmark connection: \(error.localizedDescription, privacy: .public)")
            stored = nil
        }
        guard let stored else { return }
        connection = stored
        do {
            let client = try makeClient(for: stored)
            self.client = client
            downloads.client = client
            Task { await refresh() }
        } catch {
            // Kept configured (the UI explains and offers Edit Connection), e.g. "My Library
            // Sign-In" after the library account switched to browser sign-in.
            state = .unavailable(Self.message(for: error))
        }
    }

    /// Re-validates the connection (Settings, retry after a failure).
    func refresh() async {
        guard let client else { return }
        state = .connecting
        do {
            let info = try await ShelfmarkConnector.validate(client)
            guard client === self.client else { return }
            self.info = info
            state = .connected
            downloads.resume()
        } catch {
            guard client === self.client else { return }
            state = .unavailable(Self.message(for: error))
        }
    }

    /// Stores a connection the connection screen validated.
    func save(_ connection: StoredShelfmarkConnection, client: ShelfmarkClient, info: ShelfmarkAccountInfo) throws {
        try store.save(connection)
        if let old = self.client, old !== client { Task { await old.signOut() } }
        self.connection = connection
        self.client = client
        self.info = info
        state = .connected
        downloads.client = client
        downloads.resume()
    }

    /// Forgets the connection: Keychain item, session, watched downloads and notices. Every
    /// Shelfmark screen disappears.
    func remove() async {
        let old = client
        do { try store.delete() } catch {
            logger.error("Could not delete the Shelfmark connection: \(error.localizedDescription, privacy: .public)")
        }
        connection = nil
        client = nil
        info = nil
        state = .disconnected
        pendingSearch = nil
        downloads.reset()
        handoff.reset()
        #if SHELFMARK
        if navigator.destination == .shelfmark { navigator.open(.library) }
        #endif
        await old?.signOut()
    }

    /// Opens the Shelfmark place with a search (wishlist, scan, intent, link, series).
    func openSearch(_ request: ShelfmarkSearchRequest?) {
        guard isConfigured else { return }
        pendingSearch = request
        navigator.open(.shelfmark)
    }

    /// Release ordering with the user's preferred formats and the server's default language.
    var arrangement: ShelfmarkReleaseArrangement {
        ShelfmarkReleaseArrangement(formatOrder: preferences.formatOrder, preferredLanguages: info?.config.defaultLanguages ?? [])
    }

    static func message(for error: any Error) -> String {
        if let error = error as? ShelfmarkError { return error.errorDescription ?? "Shelfmark error." }
        if let error = error as? ShelfmarkConnectionError { return error.errorDescription ?? "Shelfmark error." }
        return error.localizedDescription
    }
}

/// Per-device Shelfmark settings.
@MainActor
@Observable
final class ShelfmarkPreferences {
    private let defaults: UserDefaults
    private static let formatsKey = "shelfmark.formatOrder"

    /// Preferred formats, EPUB first.
    private(set) var formatOrder: [String]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        formatOrder = ShelfmarkReleaseArrangement.normalizedOrder(
            defaults.stringArray(forKey: Self.formatsKey) ?? ShelfmarkReleaseArrangement.defaultFormatOrder)
    }

    func setFormatOrder(_ order: [String]) {
        formatOrder = ShelfmarkReleaseArrangement.normalizedOrder(order)
        defaults.set(formatOrder, forKey: Self.formatsKey)
    }

    func reset() {
        defaults.removeObject(forKey: Self.formatsKey)
        formatOrder = ShelfmarkReleaseArrangement.defaultFormatOrder
    }
}

/// A search one screen asks another to run.
struct ShelfmarkSearchRequest: Equatable, Sendable {
    /// Free text (title, author, ISBN).
    var text: String?
    /// Provider fields (series lookups).
    var fields: [String: String] = [:]
    var sort: String?
    /// When the text is an ISBN with no results, search this title and author instead.
    var fallbackTitle: String?
    var fallbackAuthors: String?
    /// Shown above the results ("Series: Discworld").
    var label: String?

    /// Wishlist and scan: ISBN first, then title and author.
    static func wanted(isbn: String?, title: String, authors: String) -> ShelfmarkSearchRequest {
        if let isbn, !isbn.isEmpty {
            return ShelfmarkSearchRequest(text: isbn, fallbackTitle: title, fallbackAuthors: authors)
        }
        return ShelfmarkSearchRequest(text: [title, authors].filter { !$0.isEmpty }.joined(separator: " "))
    }
}

/// Is a Shelfmark book already in the CWA library? The Phase 5 matcher: an ISBN (either form)
/// first, then the normalised title with an author surname.
struct ShelfmarkLibraryMatcher: Sendable {
    let store: LibraryStore

    func libraryBookID(for book: ShelfmarkBook) -> Int? {
        for raw in book.isbns {
            if let isbn = try? ISBN(raw), let id = try? store.libraryBooks(isbn: isbn).first { return id }
        }
        return try? store.libraryBooks(title: book.title, authors: book.authorLine).first
    }

    func libraryBookIDs(for books: [ShelfmarkBook]) -> [String: Int] {
        var result: [String: Int] = [:]
        for book in books {
            if let id = libraryBookID(for: book) { result[book.id] = id }
        }
        return result
    }
}
#endif
