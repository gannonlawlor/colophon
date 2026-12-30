import Foundation
import Testing
@testable import CWAClient

/// Sign-in without a password against the live local test server (Phase 7, B3).
///
/// - The HTML fallbacks a browser sign-in uses (shelves from the sidebar and shelf pages, a
///   book's formats from its page) agree with the OPDS feeds, on the editor's session.
/// - Header-only sign-in: runs only while CWA's reverse-proxy header login is switched on
///   (scripts/test-contract.sh does that with test-server/header_login.py, sets
///   `CWA_CONTRACT_HEADER_NAME`, and restores the setting afterwards).
@Suite(
    "CWA sign-in methods (live local test server)",
    .serialized,
    .enabled(if: ContractEnvironment.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct CWASignInMethodContractTests {
    static let headerName = ProcessInfo.processInfo.environment["CWA_CONTRACT_HEADER_NAME"].flatMap { $0.isEmpty ? nil : $0 }

    @Test func htmlShelvesAndBookPagesMatchTheFeeds() async throws {
        let client = try await ContractContext.shared.client()
        defer { Task { await ContractContext.shared.saveCookies() } }
        let feedShelves = try await client.shelves()
        let pageShelves = try await client.htmlShelves()
        #expect(Set(pageShelves.map(\.id)) == Set(feedShelves.map(\.id)))
        #expect(Set(pageShelves.map(\.name)) == Set(feedShelves.map(\.name)))
        for shelf in feedShelves where shelf.kind == .regular {
            let fromFeed = try await client.shelfBooks(shelf).compactMap(\.bookID)
            let fromPage = try await client.htmlShelfBooks(shelf).compactMap(\.bookID)
            #expect(Set(fromPage) == Set(fromFeed), "shelf \(shelf.name)")
        }
        let page = try await client.listBooks(offset: 0, limit: 5)
        for book in page.books {
            let fromPage = try #require(try await client.pageDetails(bookID: book.id))
            let fromJSON = try #require(try await client.bookDetails(uuid: book.uuid))
            let stock = ContractEnvironment.expectedVersion.product == .calibreWeb
            #expect(fromPage.uuid == (stock ? "" : book.uuid), "Calibre-Web's page has no uuid")
            #expect(fromPage.formats.map(\.format) == fromJSON.formats.map(\.format))
            for (html, json) in zip(fromPage.formats, fromJSON.formats) {
                let exact = Double(json.size ?? 0), rounded = Double(html.size ?? 0)
                #expect(abs(exact - rounded) <= max(1024, exact * 0.06), "\(book.title) \(html.format) size")
            }
            #expect(fromPage.rating == (stock ? fromJSON.rating.map { $0 / 2 * 2 } : fromJSON.rating), "Calibre-Web's page has whole stars")
            #expect(fromPage.tags.sorted() == fromJSON.tags.sorted())
        }
        #expect(try await client.pageDetails(bookID: 999_999) == nil)
    }

    @Test(.enabled(if: headerName != nil, "header login is enabled only by scripts/test-contract.sh"))
    func headerOnlySignInNeedsNoLoginForm() async throws {
        let settings = try #require(ContractEnvironment.settings)
        let name = try #require(Self.headerName)
        let configuration = try ServerConfiguration(serverURL: settings.url,
                                                    customHeaders: [CustomHeader(name: name, value: settings.credentials.username)])
        let storage = HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier: "colophon.contract.header.\(UUID().uuidString)")
        let client = CWAClient(session: CWASession(configuration: configuration, transport: URLSessionTransport(cookieStorage: storage),
                                                   credentialProvider: nil, basicPolicy: .headers))
        #expect(try await client.accountName() == settings.credentials.username)
        let page = try await client.listBooks(offset: 0, limit: 1)
        #expect(page.totalNotFiltered >= 30)
        if ContractEnvironment.expectedVersion.product == .nextGen || ContractEnvironment.usesJSONAPI {
            await #expect(throws: CWAError.self, "NextGen's and CWA 5's feeds ignore the header by default") { _ = try await client.opdsBooks(offset: 0) }
            #expect(!client.supportsFeeds, "the client reads the HTML pages from now on")
            #expect(try await !client.htmlShelves().isEmpty)
        } else {
            let feed = try await client.opdsBooks(offset: 0)
            #expect(feed.entryCount > 0, "the OPDS feed accepts the header without an Authorization header")
        }
        let info = try await client.serverInfo(sampleBookID: page.books.first?.id)
        #expect(info.version.agrees(with: ContractEnvironment.expectedVersion))
        let found = try await client.probeCapabilities(version: info.version, permissions: info.permissions, sampleBookUUID: nil)
        #expect(found.singleFieldEdits == true && found.metadataProviders == true, "\(found)")

        // Another value for the header is another account, or none.
        let stranger = try ServerConfiguration(serverURL: settings.url, customHeaders: [CustomHeader(name: name, value: "no-such-account")])
        let strangerStorage = HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier: "colophon.contract.header.\(UUID().uuidString)")
        let refused = CWAClient(session: CWASession(configuration: stranger, transport: URLSessionTransport(cookieStorage: strangerStorage),
                                                    credentialProvider: nil, basicPolicy: .headers))
        await #expect(throws: CWAError.self) { _ = try await refused.accountName() }
    }
}
