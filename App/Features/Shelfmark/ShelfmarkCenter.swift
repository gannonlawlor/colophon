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
    /// Counts those requests, so the Find Book tab returns to its search for each one.
    private(set) var searchRequestID = 0
    /// The address in use when the connection has several (`nil` with one).
    private(set) var activeAddress: ServerAddress?
    /// Why an address was passed over in the last choice (no answer, another server).
    private(set) var addressNotes: [UUID: String] = [:]
    /// Addresses that showed another Shelfmark (or another account): never used until the
    /// connection is edited.
    private var rejectedAddresses: Set<UUID> = []
    private var choosing: Task<Void, Never>?

    let preferences: ShelfmarkPreferences
    let downloads: ShelfmarkDownloadsModel
    let handoff: ShelfmarkHandoff

    /// Shelfmark screens and actions show only when a connection is configured.
    var isConfigured: Bool { connection != nil }
    /// The tab bar's Find Book tab: connected, and not switched off in Settings.
    var showsFindBookTab: Bool { isConfigured && preferences.showsFindBookTab }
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
        navigator.hasFindBookTab = { [weak self] in self?.showsFindBookTab ?? false }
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
        if !stored.alternates.isEmpty {
            Task { await connectToBestAddress() }
            return
        }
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
        if connection?.alternates.isEmpty == false {
            await connectToBestAddress()
            return
        }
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

    /// The network path changed: with several addresses, the best one may be different now.
    func pathChanged() {
        guard connection?.alternates.isEmpty == false, choosing == nil else { return }
        Task { await connectToBestAddress() }
    }

    /// Uses the first address (in the user's order) whose `/api/health` answers and that signs in
    /// as the same account on the same kind of server. Shares one run between callers.
    func connectToBestAddress() async {
        if let choosing {
            await choosing.value
            return
        }
        let task = Task { [weak self] in _ = await self?.chooseAddress() }
        choosing = task
        await task.value
        choosing = nil
    }

    private func chooseAddress() async {
        guard let connection else { return }
        state = .connecting
        let answering = await healthyAddresses(connection.addresses)
        var notes: [UUID: String] = [:]
        for address in connection.addresses {
            if rejectedAddresses.contains(address.id) {
                notes[address.id] = addressNotes[address.id] ?? "Another Shelfmark or account."
                continue
            }
            guard answering.contains(address.id) else {
                notes[address.id] = "Didn’t answer."
                continue
            }
            do {
                let reuse = address.id == activeAddress?.id ? client : nil
                let candidate = try reuse ?? makeClient(for: connection.at(address))
                let info = try await ShelfmarkConnector.validate(candidate)
                let identity = ShelfmarkServerIdentity(info)
                if let known = connection.identity, known.authMode != identity.authMode || known.username != identity.username {
                    rejectedAddresses.insert(address.id)
                    notes[address.id] = "Another Shelfmark or account (\(identity.username), \(identity.authMode))."
                    logger.error("A Shelfmark address signs in elsewhere; not used")
                    continue
                }
                if connection.identity != identity {
                    var updated = connection
                    updated.identity = identity
                    try? store.save(updated)
                    self.connection = updated
                }
                if let old = client, old !== candidate { Task { await old.signOut() } }
                client = candidate
                downloads.client = candidate
                self.info = info
                activeAddress = address
                addressNotes = notes
                state = .connected
                downloads.resume()
                return
            } catch {
                notes[address.id] = Self.message(for: error)
            }
        }
        addressNotes = notes
        state = .unavailable("None of the Shelfmark addresses could be used. " + (notes.values.sorted().first ?? ""))
    }

    private func healthyAddresses(_ addresses: [ServerAddress]) async -> Set<UUID> {
        let makeTransport = self.makeTransport
        return await withTaskGroup(of: UUID?.self) { group in
            for address in addresses {
                var headers: [String: String] = [:]
                for header in address.headers where !header.name.trimmingCharacters(in: .whitespaces).isEmpty {
                    headers[header.name.trimmingCharacters(in: .whitespaces)] = header.value
                }
                guard let configuration = try? ShelfmarkConfiguration(serverURL: address.url, auth: .none, customHeaders: headers,
                                                                      userAgent: "Colophon", timeout: AddressProbe.defaultTimeout)
                else { continue }
                group.addTask {
                    let client = ShelfmarkClient(configuration: configuration, transport: makeTransport())
                    return (try? await client.health())?.isOK == true ? address.id : nil
                }
            }
            var result: Set<UUID> = []
            for await id in group { if let id { result.insert(id) } }
            return result
        }
    }

    /// Stores a connection the connection screen validated.
    func save(_ connection: StoredShelfmarkConnection, client: ShelfmarkClient, info: ShelfmarkAccountInfo) throws {
        var connection = connection
        connection.identity = ShelfmarkServerIdentity(info)
        rejectedAddresses = []
        addressNotes = [:]
        activeAddress = connection.alternates.isEmpty ? nil : connection.addresses.first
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
        activeAddress = nil
        addressNotes = [:]
        rejectedAddresses = []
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
        if request != nil { searchRequestID += 1 }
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
    private static let findBookTabKey = "shelfmark.showsFindBookTab"

    /// Preferred formats, EPUB first.
    private(set) var formatOrder: [String]
    /// Whether Find Book gets a tab of its own (on unless switched off).
    var showsFindBookTab: Bool {
        didSet { defaults.set(showsFindBookTab, forKey: Self.findBookTabKey) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        showsFindBookTab = defaults.object(forKey: Self.findBookTabKey) as? Bool ?? true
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
