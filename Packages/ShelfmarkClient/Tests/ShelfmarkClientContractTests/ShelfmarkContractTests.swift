#if SHELFMARK
import Foundation
import Testing
@testable import ShelfmarkClient

/// Contract tests against the local Shelfmark test server (docs/TEST_SERVER.md). Opt-in: every
/// test is skipped unless `SHELFMARK_CONTRACT_URL` (loopback only) and the credentials are set
/// and `/api/health` answers. scripts/test-contract.sh reads them from `.env.test`.
///
/// Everything created is undone: requests are cancelled, dismissed and the requester's history
/// cleared. Nothing is ever queued (the server has no release source by design).
enum ContractEnvironment {
    struct Settings: Sendable {
        let url: String
        let apiKey: String
        let reader: (String, String)
        let requester: (String, String)
        /// A CWA admin account (the server runs AUTH_METHOD=cwa since Phase 7).
        let admin: (String, String)?
    }

    static let settings: Settings? = {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["SHELFMARK_CONTRACT_URL"], !url.isEmpty,
              let host = URL(string: url)?.host, ShelfmarkConfiguration.isLoopback(host: host),
              let key = env["SHELFMARK_CONTRACT_API_KEY"],
              let reader = env["SHELFMARK_CONTRACT_READER_USER"], let readerPassword = env["SHELFMARK_CONTRACT_READER_PASSWORD"],
              let requester = env["SHELFMARK_CONTRACT_REQUESTER_USER"], let requesterPassword = env["SHELFMARK_CONTRACT_REQUESTER_PASSWORD"]
        else { return nil }
        let admin = env["SHELFMARK_CONTRACT_ADMIN_USER"].flatMap { user in
            env["SHELFMARK_CONTRACT_ADMIN_PASSWORD"].map { (user, $0) }
        }
        return Settings(url: url, apiKey: key, reader: (reader, readerPassword), requester: (requester, requesterPassword), admin: admin)
    }()

    static let isAvailable: Bool = {
        guard let settings, let url = URL(string: settings.url + "/api/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: request) { _, response, _ in
            box.ok = (response as? HTTPURLResponse)?.statusCode == 200
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 5)
        return box.ok
    }()

    private final class Box: @unchecked Sendable { var ok = false }

    static func client(_ auth: ShelfmarkAuth) throws -> ShelfmarkClient {
        guard let settings else { throw CancellationError() }
        return ShelfmarkClient(configuration: try ShelfmarkConfiguration(serverURL: settings.url, auth: auth, userAgent: "Colophon-ContractTests/1"))
    }

    static func key() throws -> ShelfmarkClient { try client(.apiKey(settings!.apiKey)) }
    static func reader() throws -> ShelfmarkClient { try client(.password(username: settings!.reader.0, password: settings!.reader.1)) }
    static func requester() throws -> ShelfmarkClient { try client(.password(username: settings!.requester.0, password: settings!.requester.1)) }
}

@Suite(.serialized, .enabled(if: ContractEnvironment.isAvailable, "Shelfmark test server not configured or not running"))
struct ShelfmarkContractTests {
    @Test func discoveryWithTheAPIKey() async throws {
        let client = try ContractEnvironment.key()
        #expect(try await client.health().isOK)
        let check = try await client.authCheck()
        #expect(check.authMode == .cwa && !check.authenticated) // the key is not a session
        let me = try await client.currentUser()
        #expect(me.isAdmin)
        let config = try await client.serverConfig()
        #expect(config.releaseVersion == "v1.8.0" && config.isUniversalSearch)
        let policy = try await client.requestPolicy()
        #expect(policy.isAdmin && policy.requestsEnabled)
        let sources = try await client.releaseSources()
        #expect(!sources.isEmpty && sources.allSatisfy { !$0.enabled }) // the test server's safety invariant
        let providers = try await client.metadataProviders()
        #expect(providers.configuredProvider == "openlibrary")
        let metadata = try await client.metadataConfig()
        #expect(metadata.seriesCapability == nil)
        let counts = try await client.adminRequestCounts()
        #expect(counts.total >= 0)
    }

    /// Phase 7: the server signs in with CWA accounts (AUTH_METHOD=cwa, CWA's app.db mounted
    /// read-only), as the owner's does. The library account's own username and password work;
    /// admin comes from CWA's admin role; a wrong password is refused without touching CWA.
    @Test func cwaAccountsSignInAndCarryTheirCWARole() async throws {
        let settings = try #require(ContractEnvironment.settings)
        let reader = try ContractEnvironment.reader()
        let anonymousCheck = try await reader.authCheck()
        #expect(anonymousCheck.authMode == .cwa && anonymousCheck.authMode.supportsPasswordLogin)
        try await reader.signIn()
        let check = try await reader.authCheck()
        #expect(check.authenticated && check.authMode == .cwa && !check.isAdmin)
        #expect(check.username == settings.reader.0)
        let me = try await reader.currentUser()
        #expect(me.username == settings.reader.0 && !me.isAdmin)
        await reader.signOut()

        if let admin = settings.admin {
            let client = try ContractEnvironment.client(.password(username: admin.0, password: admin.1))
            try await client.signIn()
            let adminCheck = try await client.authCheck()
            #expect(adminCheck.isAdmin && adminCheck.username == admin.0)
            #expect(try await client.requestPolicy().isAdmin)
            await client.signOut()
        }

        let wrong = try ContractEnvironment.client(.password(username: settings.reader.0, password: "not-the-password"))
        do {
            try await wrong.signIn()
            Issue.record("a wrong password signed in")
        } catch ShelfmarkError.invalidCredentials {}
    }

    @Test func wrongKeyIsUnauthorized() async throws {
        let client = try ContractEnvironment.client(.apiKey("not-the-key"))
        await #expect(throws: ShelfmarkError.unauthorized) { try await client.status() }
    }

    @Test func readerSessionSearchAndEmptyQueue() async throws {
        let client = try ContractEnvironment.reader()
        let me = try await client.currentUser()
        #expect(me.username == ContractEnvironment.settings!.reader.0 && !me.isAdmin)
        let page = try await client.search(ShelfmarkSearchQuery(text: "pride and prejudice austen", limit: 10))
        let book = try #require(page.books.first { $0.title == "Pride and Prejudice" })
        #expect(book.library?.ownsEbook == true) // the server's library check reads the CWA test library
        let detail = try await client.book(provider: book.provider, id: book.providerID)
        #expect(detail.title == "Pride and Prejudice")
        if let cover = book.coverURL {
            let data = try await client.coverData(cover)
            #expect(data.count > 100)
        }
        let releases = try await client.releases(ShelfmarkReleaseQuery(book: book))
        #expect(releases.releases.isEmpty && releases.sourcesSearched.isEmpty)
        let status = try await client.status()
        #expect(status.tasks.isEmpty)
        #expect(try await client.activeDownloadIDs().isEmpty)
        let snapshot = try await client.activity()
        #expect(snapshot.status.tasks.isEmpty)
        _ = try await client.history()
        await #expect(throws: ShelfmarkError.self) { try await client.cancelDownload(id: "colophon-contract-unknown") }
        await #expect(throws: ShelfmarkError.self) { try await client.retryDownload(id: "colophon-contract-unknown") }
        await #expect(throws: ShelfmarkError.adminRequired) { try await client.adminRequests() }
        await client.signOut()
    }

    @Test func refusalsBeforeAnyNetworkAccess() async throws {
        let reader = try ContractEnvironment.reader()
        let release = ShelfmarkRelease(source: "prowlarr", sourceID: "colophon-contract-not-a-release", title: "Contract", format: "epub")
        // The source is not configured: refused before anything is fetched.
        do {
            try await reader.queue(release, for: nil)
            Issue.record("queued on a server with no sources")
        } catch let error as ShelfmarkError {
            #expect(error.serverError?.message?.contains("unavailable") == true)
        }
        let book = ShelfmarkBook(provider: "openlibrary", providerID: "OL52267W", title: "The Time Machine", authors: ["H. G. Wells"])
        // A download-mode user must pick a release.
        await #expect(throws: ShelfmarkError.self) { try await reader.createRequest(book: book, release: nil, note: nil) }
        let requester = try ContractEnvironment.requester()
        do {
            try await requester.queue(release, for: nil)
            Issue.record("policy should refuse")
        } catch ShelfmarkError.policy(let error) {
            #expect(error.code == "policy_requires_request" && error.requiredMode == .requestBook)
        }
        await reader.signOut()
        await requester.signOut()
    }

    @Test func requestLifecycleIsRestored() async throws {
        let requester = try ContractEnvironment.requester()
        let admin = try ContractEnvironment.key()
        let caps = ShelfmarkCapabilities(isAdmin: false, policy: try await requester.requestPolicy(), sources: try await requester.releaseSources())
        #expect(caps.canRequestBook() && !caps.canSearchReleases())
        let page = try await requester.search(ShelfmarkSearchQuery(text: "the time machine wells", limit: 1))
        let book = try #require(page.books.first)
        guard case .requested(let record) = try await requester.createRequest(book: book, release: nil, note: "Colophon contract test") else {
            Issue.record("expected a request"); return
        }
        var cleanedUp = false
        defer { if !cleanedUp { Issue.record("request \(record.id) left behind") } }
        #expect(record.status == .pending && record.level == .book && record.note == "Colophon contract test")
        #expect(try await requester.myRequests().contains { $0.id == record.id })
        #expect(try await admin.adminRequests(status: .pending).contains { $0.id == record.id })
        // Book-level approval needs a release (or manual approval): refused without one.
        await #expect(throws: ShelfmarkError.self) { try await admin.fulfilRequest(id: record.id, with: .asRequested) }
        let rejected = try await admin.rejectRequest(id: record.id, adminNote: "Colophon contract test")
        #expect(rejected.status == .rejected)
        #expect(try await admin.reopenRequest(id: record.id).status == .pending)
        let cancelled = try await requester.cancelRequest(id: record.id)
        #expect(cancelled.status == .cancelled)
        try await requester.dismiss([.request(record.id)])
        try await requester.clearHistory()
        let after = try await requester.activity()
        #expect(!after.requests.contains { $0.id == record.id && $0.status == .pending })
        #expect(try await admin.adminRequests(status: .pending).allSatisfy { $0.id != record.id })
        cleanedUp = true
        await requester.signOut()
    }
}
#endif
