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

    /// On a large library the details pass (one `/ajax/book` request per book) runs for many
    /// minutes: shelves must not wait for it (docs/PERFORMANCE.md).
    @Test func shelvesAreReadBeforeThePerBookDetails() async throws {
        let app = try await signedIn(trust: CertificateTrustStore.persisted(in: freshDefaults()))
        let requests = transport.requests
        let shelves = try #require(requests.firstIndex(of: "/opds/shelfindex"))
        let firstDetails = try #require(requests.firstIndex { $0.hasPrefix("/ajax/book/") })
        let lastListing = try #require(requests.lastIndex(of: "/ajax/listbooks"))
        #expect(lastListing < shelves)
        #expect(shelves < firstDetails, "shelves first, then the details pass: \(requests)")
        #expect(app.detailsPause == nil)
    }

    /// A details request that fails after the library, formats and shelves are stored (the app
    /// suspended mid-pass) pauses the pass instead of failing the sync.
    @Test func aFailingDetailsPassIsAPauseNotAFailedSync() async throws {
        transport.failDetails = true
        let app = try await signedIn(trust: CertificateTrustStore.persisted(in: freshDefaults()))
        #expect(app.syncActivity == .idle)
        #expect(app.detailsPause == .interrupted)
        #expect(try app.store.totalBookCount() == 3)
        #expect(transport.requests.contains { $0.hasPrefix("/ajax/book/") })
        #expect(SyncStatusText.describe(app.syncActivity, detailsPause: app.detailsPause) == "Up to date. Ratings and details continue at the next sync.")
    }

    /// Signs in to http://cwa.test with a persisted pin store in `defaults`.
    private func signedIn(trust: CertificateTrustStore, whileSigningIn: () -> Void = {}) async throws -> AppModel {
        var dependencies = self.dependencies
        dependencies.trust = trust
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        whileSigningIn()
        let connection = ConnectionViewModel()
        connection.serverURL = "http://cwa.test"
        connection.username = "editor"
        connection.password = "secret"
        connection.plainHTTPAccepted = true
        await connection.validate(using: app)
        connection.continueToLibrary(using: app)
        try await waitFor { app.route == .main && !app.isSyncing }
        return app
    }

    /// Sign-out removes every trusted certificate (without a profile no pin is kept), from the
    /// App Group store the share extension and background uploads read.
    @Test func signOutForgetsTheCertificatePins() async throws {
        let defaults = freshDefaults()
        let trust = CertificateTrustStore.persisted(in: defaults)
        let app = try await signedIn(trust: trust)
        // As if the user had trusted a certificate for this address and for another server.
        trust.trust(CertificateInfo(host: "cwa.test", port: 80, sha256: "AA", subject: "cwa"))
        trust.trust(CertificateInfo(host: "elsewhere.test", port: 443, sha256: "BB", subject: "other"))

        await app.signOut()
        #expect(trust.allPins.isEmpty)
        #expect(CertificateTrustStore.persisted(in: defaults).allPins.isEmpty, "removed from the shared store too")
    }

    /// A sign-in keeps only the pins of the profile's addresses: a certificate trusted for an
    /// address that was tried and given up does not stay on the device.
    @Test func signingInForgetsPinsOfAddressesGivenUp() async throws {
        let defaults = freshDefaults()
        let trust = CertificateTrustStore.persisted(in: defaults)
        _ = try await signedIn(trust: trust) {
            // The user trusted a certificate for a mistyped address, then for the right one.
            trust.trust(CertificateInfo(host: "typo.test", port: 443, sha256: "CC", subject: "typo"))
            trust.trust(CertificateInfo(host: "cwa.test", port: 80, sha256: "AA", subject: "cwa"))
        }
        #expect(CertificateTrustStore.persisted(in: defaults).allPins.map(\.certificate.key) == ["cwa.test:80"])
    }

    /// Launching without a profile forgets pins left by a sign-in that was abandoned.
    @Test func launchWithoutAProfileForgetsAbandonedPins() async throws {
        let defaults = freshDefaults()
        let trust = CertificateTrustStore.persisted(in: defaults)
        trust.trust(CertificateInfo(host: "abandoned.test", port: 443, sha256: "DD", subject: "abandoned"))
        var dependencies = self.dependencies
        dependencies.trust = trust
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        #expect(app.route == .signedOut)
        #expect(CertificateTrustStore.persisted(in: defaults).allPins.isEmpty)
    }

    /// Removing an address in Settings removes its pin; the remaining addresses keep theirs (a
    /// changed certificate is still refused for them).
    @Test func removingAnAddressForgetsItsPin() async throws {
        let defaults = freshDefaults()
        let trust = CertificateTrustStore.persisted(in: defaults)
        let app = try await signedIn(trust: trust)
        let primary = try #require(app.session?.account.primary)
        let lan = ServerAddress(url: "https://lan.test:8443", label: "Home")
        trust.trust(CertificateInfo(host: "cwa.test", port: 80, sha256: "AA", subject: "cwa"))
        trust.trust(CertificateInfo(host: "lan.test", port: 8443, sha256: "EE", subject: "lan"))
        await app.updateAddresses([primary, lan])
        #expect(trust.allPins.map(\.certificate.key) == ["cwa.test:80", "lan.test:8443"], "both addresses keep their pins")

        await app.updateAddresses([primary])
        #expect(CertificateTrustStore.persisted(in: defaults).allPins.map(\.certificate.key) == ["cwa.test:80"])
    }

    /// CWA's own OpenID Connect button leads from CWA's sign-in page to the provider's host; when
    /// that host's certificate is trusted in the sheet, the sign-in continues at the provider's
    /// page rather than at the server's start page (which is CWA's sign-in page again).
    @Test func trustingAnIdentityProvidersCertificateContinuesAtItsPage() throws {
        let provider = try #require(URL(string: "https://dex.example.lan:8443/dex/auth?state=abc"))
        #expect(BrowserSignInModel.continuesAt(provider, trustedHost: "dex.example.lan", serverHost: "books.example.lan"))
        #expect(!BrowserSignInModel.continuesAt(try #require(URL(string: "https://books.example.lan/login")),
                                                trustedHost: "books.example.lan", serverHost: "books.example.lan"),
                "the server's own page starts over, with its custom headers")
        #expect(!BrowserSignInModel.continuesAt(provider, trustedHost: "other.example.lan", serverHost: "books.example.lan"))
        #expect(!BrowserSignInModel.continuesAt(try #require(URL(string: "http://dex.example.lan/dex/auth")),
                                                trustedHost: "dex.example.lan", serverHost: "books.example.lan"))
    }

    /// A gateway's sign-in page on another host with a private certificate (Authelia's portal
    /// behind Caddy's internal CA): the certificate trusted in the sign-in sheet becomes part of
    /// the address, so the cleanup after sign-in and after editing addresses keeps its pin, and it
    /// goes when the address goes.
    @Test func aGatewaySignInHostTrustedInTheSheetStaysWithItsAddress() async throws {
        let defaults = freshDefaults()
        let trust = CertificateTrustStore.persisted(in: defaults)
        let app = try await signedIn(trust: trust)
        trust.trust(CertificateInfo(host: "cwa.test", port: 80, sha256: "AA", subject: "cwa"))
        trust.trust(CertificateInfo(host: "auth.gw.test", port: 8443, sha256: "FF", subject: "auth"))
        await app.renewWebSession(BrowserSignInResult(username: "editor", cookies: [],
                                                      trustedSignInHosts: [URL(string: "https://auth.gw.test:8443")!]))
        let primary = try #require(app.session?.account.primary)
        #expect(primary.signInHosts == ["https://auth.gw.test:8443"])
        #expect(try accounts.load()?.primary.signInHosts == ["https://auth.gw.test:8443"], "stored with the profile")

        await app.updateAddresses([primary])
        #expect(CertificateTrustStore.persisted(in: defaults).allPins.map(\.certificate.key).sorted()
                == ["auth.gw.test:8443", "cwa.test:80"], "the cleanup keeps the gateway's pin")

        await app.updateAddresses([ServerAddress(url: "https://lan.test:8443")])
        #expect(!CertificateTrustStore.persisted(in: defaults).allPins.map(\.certificate.key).contains("auth.gw.test:8443"),
                "removing the address removes its gateway's pin")
    }

    /// Editing an address keeps its sign-in hosts while it still points at the same server.
    @Test func editingAnAddressKeepsItsSignInHostsOnlyForTheSameServer() {
        let address = ServerAddress(url: "https://books.gw.test:8443", signInHosts: ["https://auth.gw.test:8443"])
        #expect(AddressEditorSheet.keptSignInHosts(of: address, newURL: "https://books.gw.test:8443/") == ["https://auth.gw.test:8443"])
        #expect(AddressEditorSheet.keptSignInHosts(of: address, newURL: "https://other.test").isEmpty)
        #expect(AddressEditorSheet.keptSignInHosts(of: nil, newURL: "https://books.gw.test:8443").isEmpty)
    }

    /// Settings → Offline → Clear Caches also forgets the provider cover previews.
    @Test func clearCachesForgetsProviderPreviews() async {
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        let url = URL(string: "https://covers.provider.test/1.jpg")!
        app.providerImages.approve(url)
        #expect(app.providerImages.allows(url))
        app.clearCoverCaches()
        #expect(!app.providerImages.allows(url))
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

    /// The details pass on a large library takes many minutes: its progress says how long is left.
    @Test func statusTextEstimatesTheTimeLeft() {
        func text(_ seconds: Double?) -> String {
            SyncStatusText.describe(.running(SyncProgress(phase: .details, completed: 1200, total: 20000, estimatedSecondsRemaining: seconds)))
        }
        #expect(text(nil) == "Reading ratings and details 1200 of 20000")
        #expect(text(10) == "Reading ratings and details 1200 of 20000", "a few seconds are not worth saying")
        #expect(text(70) == "Reading ratings and details 1200 of 20000, about a minute left")
        #expect(text(14 * 60 + 20) == "Reading ratings and details 1200 of 20000, about 14 minutes left")
        #expect(text(65 * 60) == "Reading ratings and details 1200 of 20000, about an hour left")
        #expect(text(3 * 3600 + 600) == "Reading ratings and details 1200 of 20000, about 3 hours left")
        #expect(text(.infinity) == "Reading ratings and details 1200 of 20000")
    }

    @MainActor @Test func pausedDetailsAreExplained() {
        #expect(DetailsPauseReason.current(lowPowerMode: true, lowDataMode: true) == .lowPowerMode)
        #expect(DetailsPauseReason.current(lowPowerMode: false, lowDataMode: true) == .lowDataMode)
        #expect(DetailsPauseReason.current(lowPowerMode: false, lowDataMode: false) == nil)
        #expect(SyncStatusText.describe(.idle, detailsPause: nil) == "Up to date")
        #expect(SyncStatusText.describe(.idle, detailsPause: .lowPowerMode)
                == "Up to date. Ratings and details wait while Low Power Mode is on.")
        #expect(SyncStatusText.describe(.idle, detailsPause: .interrupted) == "Up to date. Ratings and details continue at the next sync.")
        let now = Date()
        #expect(SyncStatusLine.idleText(lastSync: now, now: now, detailsPause: .lowDataMode)
                == "Updated just now. Ratings and details wait while Low Data Mode is on.")
        #expect(SyncStatusLine.idleText(lastSync: now, now: now, detailsPause: .interrupted) == "Updated just now",
                "an interrupted pass just continues; the library line does not mention it")
    }
}
