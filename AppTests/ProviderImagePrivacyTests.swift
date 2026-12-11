import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import SwiftUI
import Testing
import UIKit
@testable import Colophon

/// Answers and records requests to the test's provider image hosts (`*.provider.test`). It is
/// put in front of the provider-image gate's own session and also registered globally, so an
/// `AsyncImage` or `URLSession.shared` call that bypassed the gate would be recorded too.
final class ProviderHostRecorder: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var urls: [URL] = []
    /// A 1×1 PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    static var recorded: [URL] { lock.withLock { urls } }
    static func reset() { lock.withLock { urls = [] } }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host()?.hasSuffix(".provider.test") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.withLock { Self.urls.append(url) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.png)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// The user's server: `FakeServerTransport` plus the metadata routes, recording every request's
/// host. Provider results carry covers on `*.provider.test` hosts.
final class MetadataServerTransport: HTTPTransport, @unchecked Sendable {
    let inner = FakeServerTransport()
    private let lock = NSLock()
    private var _hosts: [String] = []
    var hosts: [String] { lock.withLock { _hosts } }

    static let googleCover = "https://books.google.provider.test/covers/emma.jpg"
    static let amazonCover = "https://m.media-amazon.provider.test/images/emma.jpg"
    static let isbnCover = "https://covers.openlibrary.provider.test/b/isbn/9780000000002-L.jpg"

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let url = request.url ?? URL(fileURLWithPath: "/")
        lock.withLock { _hosts.append(url.host() ?? "") }
        func json(_ text: String) -> HTTPResponse {
            HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data(text.utf8), url: url)
        }
        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/metadata/provider"):
            return json(#"[{"name": "Google", "active": true, "initial": true, "id": "google", "globally_enabled": true},"#
                        + #"{"name": "Amazon", "active": true, "initial": true, "id": "amazon", "globally_enabled": true}]"#)
        case ("POST", "/metadata/provider/google"):
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            let cover = body.contains("978") ? Self.isbnCover : Self.googleCover
            return json(Self.record(id: "g1", provider: "google", name: "Google", cover: cover, isbn: body.contains("978")))
        case ("POST", "/metadata/provider/amazon"):
            return json(Self.record(id: "a1", provider: "amazon", name: "Amazon", cover: Self.amazonCover, isbn: false))
        default:
            return try await inner.send(request)
        }
    }

    static func record(id: String, provider: String, name: String, cover: String, isbn: Bool) -> String {
        let identifiers = isbn ? #"{"isbn": "9780000000002"}"# : #"{"\#(provider)": "\#(id)"}"#
        return """
            [{"authors": ["Jane Austen"], "cover": "\(cover)", "description": "A novel.", "id": "\(id)",
              "identifiers": \(identifiers), "languages": [], "publishedDate": "2003-04-01", "publisher": "Penguin",
              "series": null, "series_index": null, "source": {"description": "\(name)", "id": "\(provider)", "link": ""},
              "tags": ["Fiction"], "title": "\(isbn ? "The Unwritten Book" : "Emma")"}]
            """
    }

    func clearCookies() async { await inner.clearCookies() }
    func clearCookies(forHost host: String) async { await inner.clearCookies(forHost: host) }
    func addCookies(_ cookies: [HTTPCookie]) async { await inner.addCookies(cookies) }
}

@Suite("provider cover previews", .serialized)
@MainActor
struct ProviderImagePrivacyTests {
    let server = MetadataServerTransport()
    let app: AppModel
    let client: CWAClient

    init() throws {
        URLProtocol.registerClass(ProviderHostRecorder.self)
        ProviderHostRecorder.reset()
        let suite = "colophon.tests.\(UUID().uuidString)"
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        var dependencies = AppDependencies(accountStore: InMemoryAccountStore(), libraryStore: try LibraryStore.inMemory(),
                                           rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
                                           transport: server)
        dependencies.preferencesSuite = suite
        dependencies.providerImages = ProviderImageFetcher(diskCacheName: nil, protocolClasses: [ProviderHostRecorder.self])
        app = AppModel(dependencies: dependencies)
        client = dependencies.makeClient(configuration: try ServerConfiguration(serverURL: "http://cwa.test"),
                                         credentials: StaticCredentialProvider(Credentials(username: "editor", password: "secret")))
    }

    /// The live search path (providers and searches through the user's server); the book and its
    /// current cover are stubs (they are server requests too, and not what is tested here).
    var service: MetadataFetchService {
        let client = self.client
        return MetadataFetchService(
            providers: { try await client.metadataProviders() },
            search: { query, provider in try await client.searchMetadata(query: query, providerID: provider) },
            loadBook: { _, _ in MetadataEditorTests.snapshot(MetadataFetchTests.book) },
            save: { _, _, _, _ in SaveReport() },
            replaceCover: { _, _, _ in },
            currentCover: { _ in ProviderHostRecorder.png }
        )
    }

    @MainActor
    final class Window {
        /// In the test host's window scene: a window without a scene is never drawn, so the views
        /// in it would never start a load (and an empty record would prove nothing).
        let window: UIWindow = {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let window = if let scene { UIWindow(windowScene: scene) } else { UIWindow() }
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            return window
        }()
        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    func show(_ view: some View) -> Window {
        let holder = Window()
        let host = UIHostingController(rootView: view.environment(app).environment(app.providerImages))
        holder.window.rootViewController = host
        holder.window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        return holder
    }

    /// Gives the views time to start any image load.
    func settle() async throws {
        try await Task.sleep(for: .milliseconds(600))
    }

    var providerRequests: [URL] { ProviderHostRecorder.recorded }

    // MARK: - Off (the default)

    @Test func theSwitchIsOffByDefaultAndReadsALaunchArgument() {
        #expect(app.providerImages.loadsAutomatically == false)
        let defaults = freshDefaults()
        defaults.set("YES", forKey: ProviderImageGate.defaultsKey)
        #expect(ProviderImageGate(fetcher: ProviderImageFetcher(diskCacheName: nil), defaults: defaults).loadsAutomatically)
    }

    @Test func withPreviewsOffNothingGoesToAProviderHost() async throws {
        // 1. Fetch Metadata: search through the server, results on screen.
        let search = MetadataSearchModel(subject: MetadataFetchTests.subject, service: service, vocabulary: LibraryVocabulary())
        let fetch = show(MetadataFetchView(model: search, context: .detail(onReview: { _ in }), service: service,
                                           vocabulary: LibraryVocabulary(), canEdit: true))
        await waitUntil({ search.visibleProposals.count == 2 })
        try await settle()

        // 2. ISBN lookup through the server's providers.
        let lookup = ISBNLookupModel(service: .live(store: app.store, fetch: service))
        let scan = show(NavigationStack { ISBNResultView(model: lookup) })
        lookup.start(try ISBN("9780000000002"))
        await waitUntil({ lookup.selected != nil })
        try await settle()

        // 3. The comparison screen for the first result.
        let proposal = try #require(search.visibleProposals.first { $0.coverURL == MetadataServerTransport.googleCover })
        let comparison = ProposalComparisonModel(subject: MetadataFetchTests.subject, proposal: proposal, service: service,
                                                 images: app.providerImages, vocabulary: LibraryVocabulary(), canEdit: true)
        let compare = show(NavigationStack { ProposalComparisonView(model: comparison, context: .detail(onReview: { _ in }), onFinished: {}) })
        await waitUntil({ comparison.loadState == .loaded && !comparison.proposedCover.isLoading })
        #expect(comparison.proposedCover.awaitsPermission, "the comparison offers Load Preview instead of loading")
        #expect(comparison.proposedCover.image == nil)
        #expect(comparison.currentCover.image != nil, "the server's own cover still loads")
        try await settle()

        // 4. The wishlist with an item that came from a lookup (it keeps the provider's address).
        lookup.addToWishlist()
        let item = try #require(try app.store.wishlistItems().first)
        #expect(item.coverURL == MetadataServerTransport.isbnCover)
        let wishlist = show(NavigationStack { WishlistList() })
        let detail = show(NavigationStack { WishlistItemDetail(itemID: item.id) })
        try await settle()

        #expect(providerRequests.isEmpty, "requests to provider hosts: \(providerRequests)")
        #expect(Set(server.hosts) == ["cwa.test"], "every other request went to the user's server")
        #expect(server.hosts.count >= 4, "the searches and the lookup did go through the server")

        // Control: the same screens do load the covers once previews are on, so the empty record
        // above is not an artefact of the views never loading.
        app.providerImages.loadsAutomatically = true
        await waitUntil({ Set(providerRequests.map(\.absoluteString)).isSuperset(of: [
            MetadataServerTransport.googleCover, MetadataServerTransport.amazonCover, MetadataServerTransport.isbnCover,
        ]) })
        for window in [fetch, scan, compare, wishlist, detail] { window.close() }
    }

    @Test func loadPreviewLoadsOnlyThatImage() async throws {
        let first = try #require(URL(string: MetadataServerTransport.googleCover))
        let rows = show(VStack {
            RemoteCoverThumbnail(url: MetadataServerTransport.googleCover, width: 44)
            RemoteCoverThumbnail(url: MetadataServerTransport.amazonCover, width: 44)
            RemoteCover(url: MetadataServerTransport.isbnCover, title: "T", authors: "A", width: 64)
        })
        try await settle()
        #expect(providerRequests.isEmpty)

        app.providerImages.approve(first)
        await waitUntil({ !providerRequests.isEmpty })
        try await settle()
        #expect(providerRequests == [first], "only the image the user asked for")
        rows.close()
    }

    @Test func theComparisonsLoadPreviewAsksOnceAndShowsTheSize() async throws {
        let search = MetadataSearchModel(subject: MetadataFetchTests.subject, service: service, vocabulary: LibraryVocabulary())
        search.search()
        await waitUntil({ search.visibleProposals.count == 2 })
        let proposal = try #require(search.visibleProposals.first { $0.coverURL == MetadataServerTransport.amazonCover })
        let comparison = ProposalComparisonModel(subject: MetadataFetchTests.subject, proposal: proposal, service: service,
                                                 images: app.providerImages, vocabulary: LibraryVocabulary(), canEdit: true)
        await comparison.load()
        #expect(comparison.proposedCover.awaitsPermission)
        #expect(providerRequests.isEmpty)

        await comparison.loadProposedPreview()
        #expect(comparison.proposedCover.pixelSize == CGSize(width: 1, height: 1))
        #expect(providerRequests.map(\.absoluteString) == [MetadataServerTransport.amazonCover])
        // Applying the cover sends only its address to the server, which downloads it.
        #expect(comparison.comparison?.coverURL == nil || comparison.comparison?.coverURL == MetadataServerTransport.amazonCover)
    }

    @Test func cachedImagesStayVisibleWithPreviewsOff() async throws {
        let url = try #require(URL(string: MetadataServerTransport.googleCover))
        app.providerImages.loadsAutomatically = true
        _ = try await app.providerImages.image(for: url)
        #expect(providerRequests.count == 1)

        app.providerImages.loadsAutomatically = false
        #expect(app.providerImages.fetcher.isCached(url))
        _ = try await app.providerImages.image(for: url)
        #expect(providerRequests.count == 1, "served from the cache, no new request")
        let other = try #require(URL(string: MetadataServerTransport.amazonCover))
        await #expect(throws: ProviderImageFetcher.Refusal.notAllowed) { try await app.providerImages.image(for: other) }
        #expect(providerRequests.count == 1)

        // Sign-out forgets the cache and any per-image permission.
        app.providerImages.approve(other)
        app.providerImages.removeAll()
        #expect(!app.providerImages.fetcher.isCached(url))
        #expect(!app.providerImages.allows(other))
    }

    @Test func aTypedCoverAddressIsADeliberateRequest() async throws {
        let model = CoverEditorModel(bookID: 7, title: "Emma", images: app.providerImages) { _ in
            throw CWAError.rejected("not uploaded in this test")
        }
        model.urlText = "https://images.typed.provider.test/cover.png"
        await model.loadURL()
        #expect(model.error == nil)
        #expect(providerRequests.map(\.absoluteString) == ["https://images.typed.provider.test/cover.png"])

        model.urlText = "ftp://images.typed.provider.test/cover.png"
        await model.loadURL()
        #expect(model.error != nil)
        #expect(providerRequests.count == 1)
    }

    @Test func onlyWebAddressesAreImageAddresses() {
        #expect(ProviderImageFetcher.address("https://a.example/c.jpg") != nil)
        #expect(ProviderImageFetcher.address(" http://a.example/c.jpg ") != nil)
        #expect(ProviderImageFetcher.address("file:///etc/passwd") == nil)
        #expect(ProviderImageFetcher.address("data:image/png;base64,AAAA") == nil)
        #expect(ProviderImageFetcher.address("/cover/7") == nil)
        #expect(ProviderImageFetcher.address(nil) == nil)
    }
}

