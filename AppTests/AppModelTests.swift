import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

@MainActor
@Suite("app model and connection flow")
struct AppModelTests {
    let transport = FakeServerTransport()
    let accounts = InMemoryAccountStore()
    let dependencies: AppDependencies

    init() throws {
        dependencies = AppDependencies(
            accountStore: accounts,
            libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
            transport: transport
        )
    }

    func waitFor(_ condition: () -> Bool, timeout: Duration = .seconds(5)) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            guard clock.now < deadline else {
                Issue.record("condition not met in time")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func launchWithoutAccountShowsConnection() async {
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        #expect(app.route == .signedOut)
    }

    @Test func connectSyncAndSignOut() async throws {
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)

        let connection = ConnectionViewModel()
        connection.serverURL = "http://cwa.test"
        connection.username = "editor"
        connection.password = "secret"
        #expect(!connection.canSubmit, "plain HTTP to another machine needs the user's acceptance (Phase 7, B4)")
        connection.plainHTTPAccepted = true
        #expect(connection.canSubmit)
        await connection.validate(using: app)
        guard case .validated(let result) = connection.state else {
            Issue.record("expected validation to succeed, got \(connection.state)")
            return
        }
        #expect(result.info.version == .tested)
        #expect(result.info.permissions.canEdit)
        #expect(result.bookTotal == 3)

        connection.continueToLibrary(using: app)
        #expect(try accounts.load()?.username == "editor")
        try await waitFor { app.route == .main && !app.isSyncing }
        #expect(try app.store.totalBookCount() == 3)
        #expect(transport.logins == 1, "the signed-in session reuses the connection screen's login")

        await app.signOut()
        #expect(app.route == .signedOut)
        #expect(try accounts.load() == nil)
        #expect(try app.store.totalBookCount() == 0)
        #expect(transport.cookieClears >= 2)
    }

    /// Sign-out removes the certificates trusted for the profile's addresses (and only those),
    /// from the App Group store the share extension and background uploads read.
    @Test func signOutForgetsTheProfilesCertificatePins() async throws {
        let defaults = freshDefaults()
        var dependencies = self.dependencies
        let trust = CertificateTrustStore.persisted(in: defaults)
        dependencies.trust = trust
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        let connection = ConnectionViewModel()
        connection.serverURL = "http://cwa.test"
        connection.username = "editor"
        connection.password = "secret"
        connection.plainHTTPAccepted = true
        await connection.validate(using: app)
        connection.continueToLibrary(using: app)
        try await waitFor { app.route == .main && !app.isSyncing }
        // As if the user had trusted a certificate for this address and for another server.
        trust.trust(CertificateInfo(host: "cwa.test", port: 80, sha256: "AA", subject: "cwa"))
        trust.trust(CertificateInfo(host: "elsewhere.test", port: 443, sha256: "BB", subject: "other"))

        await app.signOut()
        #expect(trust.pin(host: "cwa.test", port: 80) == nil)
        #expect(trust.pin(host: "elsewhere.test", port: 443) != nil, "pins of other addresses are not the profile's")
        let shared = CertificateTrustStore.persisted(in: defaults)
        #expect(shared.allPins.map(\.certificate.key) == ["elsewhere.test:443"], "removed from the shared store too")
    }

    @Test func relaunchWithSyncedLibraryOpensMain() async throws {
        try accounts.save(StoredAccount(serverURL: "http://cwa.test", username: "editor", password: "secret", customHeaders: []))
        try dependencies.libraryStore.setSyncDate(Date(), for: SyncStateKey.lastFullSync)
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        #expect(app.route == .main)
        try await waitFor { !app.isSyncing }
        #expect(transport.logins == 1, "silent re-login from the Keychain credentials")
    }

    @Test func resetOnLaunchForgetsEverything() async throws {
        try accounts.save(StoredAccount(serverURL: "http://cwa.test", username: "editor", password: "secret", customHeaders: []))
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: true)
        #expect(app.route == .signedOut)
        #expect(try accounts.load() == nil)
    }

    @Test func wrongPasswordIsReported() async {
        let app = AppModel(dependencies: dependencies)
        let connection = ConnectionViewModel()
        connection.serverURL = "cwa.test"
        connection.username = "editor"
        connection.password = "wrong"
        // "cwa.test" becomes https://cwa.test; the fake transport ignores the scheme.
        await connection.validate(using: app)
        guard case .failed(let message) = connection.state else {
            Issue.record("expected failure")
            return
        }
        #expect(message.contains("username or password"))
        #expect(app.route == .launching)
    }
}

@MainActor
@Suite("connection form")
struct ConnectionFormTests {
    @Test func headersAndSubmitState() {
        let model = ConnectionViewModel()
        #expect(!model.canSubmit)
        model.serverURL = "https://books.example"
        model.username = "u"
        model.password = "p"
        #expect(model.canSubmit)
        model.headers = [HeaderRow(name: " X-Gateway ", value: "v"), HeaderRow(name: "  ", value: "ignored")]
        #expect(model.customHeaders == [CustomHeader(name: "X-Gateway", value: "v")])
    }

    @Test func invalidURL() async throws {
        let dependencies = AppDependencies(
            accountStore: InMemoryAccountStore(), libraryStore: try LibraryStore.inMemory(),
            rateLimiter: LoginRateLimiter(), transport: FakeServerTransport()
        )
        let model = ConnectionViewModel()
        model.serverURL = "ftp://nope"
        model.username = "u"
        model.password = "p"
        await model.validate(using: AppModel(dependencies: dependencies))
        guard case .failed = model.state else {
            Issue.record("expected failure")
            return
        }
        model.didEdit()
        guard case .editing = model.state else {
            Issue.record("editing resets the state")
            return
        }
    }
}

@Suite("keychain and status text")
struct SupportTests {
    @Test func keychainRoundTrip() throws {
        let store = KeychainAccountStore(service: "com.jackabee.colophon.tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        #expect(try store.load() == nil)
        let account = StoredAccount(serverURL: "https://x", username: "u", password: "p",
                                    customHeaders: [CustomHeader(name: "X-A", value: "secret")])
        try store.save(account)
        #expect(try store.load() == account)
        try store.save(StoredAccount(serverURL: "https://y", username: "u", password: "p2", customHeaders: []))
        #expect(try store.load()?.password == "p2")
        try store.delete()
        #expect(try store.load() == nil)
    }

    @Test func statusText() {
        #expect(SyncStatusText.describe(.idle) == "Up to date")
        #expect(SyncStatusText.describe(.running(SyncProgress(phase: .listing, completed: 500, total: 3000))) == "Reading the library 500 of 3000")
        #expect(SyncStatusText.describe(.failed("Offline")) == "Offline")
    }
}
