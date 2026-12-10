import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

/// Read-only by default on a server version Colophon has not been tested with, the write
/// self-check that turns editing on, and the capabilities stored with the profile.
@MainActor
@Suite("editing on untested server versions")
struct EditingAccessTests {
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

    /// Signs in through the connection screen and waits for the first sync and the probe.
    func signIn(version: String) async throws -> AppModel {
        transport.version = version
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        let connection = ConnectionViewModel()
        connection.serverURL = "http://cwa.test"
        connection.username = "editor"
        connection.password = "secret"
        connection.plainHTTPAccepted = true
        await connection.validate(using: app)
        connection.continueToLibrary(using: app)
        await waitUntil { app.route == .main && !app.isSyncing && app.session?.account.capabilities != nil }
        return app
    }

    @Test func theTestedVersionWritesAndItsCapabilitiesAreStored() async throws {
        let app = try await signIn(version: "CWA/v4.0.8")
        #expect(app.writeBlockReason == nil)
        let stored = try #require(try accounts.load()?.capabilities)
        #expect(stored.serverVersion == "CWA/v4.0.8")
        #expect(stored.singleFieldEdits == true && stored.toggleRoutes == true && stored.metadataProviders == true)
        #expect(app.session?.client.capabilities == stored, "the session goes by them")
        #expect(app.mayEditBooks && app.metadataFetch != nil)
        #expect(transport.logins == 1, "the probe spends no login")
        #expect(transport.writes.isEmpty, "the probe writes nothing")
    }

    @Test func anUntestedVersionIsReadOnlyUntilEditingIsTurnedOn() async throws {
        let app = try await signIn(version: "CWA/v4.1.0")
        let reason = try #require(app.writeBlockReason)
        #expect(reason.contains("4.1.0") && reason.contains("Settings"))
        #expect(app.writeBlockSymbol == "lock")
        #expect(app.reachability.writeBlockReason == nil, "the server is reachable: reads and downloads go on")

        let plan = try #require(app.writeSelfCheckPlan())
        #expect(plan.bookID == 1, "the oldest book without a series")
        let outcome = await app.turnOnEditing(plan)
        #expect(outcome == .passed)
        #expect(transport.writes == ["/ajax/editbooks/series_index", "/ajax/editbooks/series_index"])
        #expect(app.writeBlockReason == nil)
        let grant = try #require(try accounts.load()?.writeAccess)
        #expect(grant.version == "4.1.0" && grant.checkedBookID == 1)

        app.turnOffEditing()
        #expect(app.writeBlockReason != nil)
        #expect(try accounts.load()?.writeAccess == nil)
    }

    @Test func aGrantForAnotherVersionAsksAgainAndIsKeptForTheRecord() async throws {
        var account = StoredAccount(serverURL: "http://cwa.test", username: "editor", password: "secret", customHeaders: [])
        account.writeAccess = WriteAccessGrant(version: "4.1.0")
        account.capabilities = ServerCapabilities(serverVersion: "CWA/v4.1.0", singleFieldEdits: true)
        try accounts.save(account)
        try dependencies.libraryStore.setSyncDate(Date(), for: SyncStateKey.lastFullSync)
        transport.version = "CWA/v4.2.0"
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        if app.serverInfo == nil {
            #expect(app.writeBlockReason == nil, "before the server is read, the stored version and its grant apply")
        }
        await waitUntil { app.serverInfo != nil && app.session?.account.capabilities?.serverVersion == "CWA/v4.2.0" }
        let reason = try #require(app.writeBlockReason)
        #expect(reason.contains("4.2.0") && reason.contains("4.1.0"), "\(reason)")
    }

    @Test func nothingKnownMeansNoWrites() async throws {
        // A profile saved by an earlier build, before the version is read.
        try accounts.save(StoredAccount(serverURL: "http://cwa.test", username: "editor", password: "secret", customHeaders: []))
        try dependencies.libraryStore.setSyncDate(Date(), for: SyncStateKey.lastFullSync)
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)
        if app.serverInfo == nil {
            #expect(app.writeBlockReason?.contains("version") == true)
        }
        await waitUntil { app.serverInfo != nil }
        #expect(app.writeBlockReason == nil, "4.0.8 once read")
    }

    @Test func backgroundWritersFollowTheGate() async throws {
        let app = try await signIn(version: "CWA/v4.1.0")
        #expect(!app.uploads.mayUpload())
        #expect(!app.reading.mayWrite())
        #expect(app.bulk.writeBlockReason() != nil)
        _ = await app.turnOnEditing(try #require(app.writeSelfCheckPlan()))
        #expect(app.uploads.mayUpload() && app.reading.mayWrite() && app.bulk.writeBlockReason() == nil)
    }

    @Test func absentCapabilitiesHideWhatTheServerLacks() async throws {
        let app = try await signIn(version: "CWA/v4.0.8")
        var account = try #require(app.session?.account)
        account.capabilities?.singleFieldEdits = false
        account.capabilities?.metadataProviders = false
        account.capabilities?.cwaAdminRoutes = false
        app.keepAccount(account)
        #expect(!app.mayEditBooks)
        #expect(app.metadataFetch == nil)
        #expect(app.makeAdminModel() == nil && !app.showsAdmin)
    }

    @Test func theStoredProfileRoundTripsWithAndWithoutTheNewFields() throws {
        var account = StoredAccount(serverURL: "http://cwa.test", username: "editor", password: "secret", customHeaders: [])
        let plain = try JSONDecoder().decode(StoredAccount.self, from: JSONEncoder().encode(account))
        #expect(plain.capabilities == nil && plain.writeAccess == nil)
        account.capabilities = ServerCapabilities(serverVersion: "CWA/v4.1.0", toggleRoutes: false)
        account.writeAccess = WriteAccessGrant(version: "4.1.0", grantedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let full = try JSONDecoder().decode(StoredAccount.self, from: JSONEncoder().encode(account))
        #expect(full.capabilities?.toggleRoutes == false && full.writeAccess == account.writeAccess)
        #expect(full.versionWriteBlockReason(current: nil) == nil, "the stored version is covered by the grant")
        #expect(full.versionWriteBlockReason(current: ServerVersion("CWA/v4.1.1")) != nil)
    }
}
