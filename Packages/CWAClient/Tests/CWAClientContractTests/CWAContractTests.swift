import Foundation
import Testing
@testable import CWAClient

/// Runs `CWAClient` against the live local test server (docs/TEST_SERVER.md). Read-only:
/// nothing here changes the library. Expectations are written against the seed library
/// (34 books, `editor` account) but tolerate extra books such as the spike's throwaway.
@Suite(
    "CWA contract (live local test server)",
    .serialized,
    .enabled(if: ContractEnvironment.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct CWAContractTests {
    func client() async throws -> CWAClient {
        try await ContractContext.shared.client()
    }

    func finish() async {
        await ContractContext.shared.saveCookies()
    }

    @Test func healthReportsTheTestedVersion() async throws {
        let version = try await client().serverVersion()
        #expect(version.agrees(with: ContractEnvironment.expectedVersion))
    }

    @Test func listBooksPagesConsistently() async throws {
        let client = try await client()
        let all = try await client.listBooks(offset: 0, limit: 500)
        #expect(all.total >= 34)
        #expect(all.books.count == all.total)
        let first = try await client.listBooks(offset: 0, limit: 10)
        let second = try await client.listBooks(offset: 10, limit: 10)
        #expect(first.books.map(\.id) + second.books.map(\.id) == Array(all.books.prefix(20)).map(\.id))
        // Newest first by date added.
        #expect(all.books.map(\.dateAdded) == all.books.map(\.dateAdded).sorted(by: >))
        let hound = try #require(all.books.first { $0.title == "The Hound of the Baskervilles" })
        #expect(hound.tags.contains("Holmes, Sherlock"))
        #expect(hound.series == "Sherlock Holmes")
        let federalist = try #require(all.books.first { $0.title == "The Federalist Papers" })
        #expect(federalist.authors.count == 3)
        let beyond = try await client.listBooks(offset: 100_000, limit: 10)
        #expect(beyond.books.isEmpty)
        await finish()
    }

    @Test func serverInfoForTheEditorAccount() async throws {
        let client = try await client()
        let first = try #require(try await client.listBooks(offset: 0, limit: 1).books.first)
        let info = try await client.serverInfo(sampleBookID: first.id)
        #expect(info.version.agrees(with: ContractEnvironment.expectedVersion))
        #expect(info.permissions.canEdit)
        #expect(info.permissions.canUpload)
        #expect(!info.permissions.isAdmin)
        #expect(info.permissions.canDelete == false)
        #expect(info.permissions.canDownload == true)
        await finish()
    }

    /// Phase 7: the login page, read without cookies while signed in, leaves the session alone.
    @Test func loginPageSaysHowToSignInAndThatMailIsNotSetUp() async throws {
        let client = try await client()
        let before = try await client.listBooks(offset: 0, limit: 1)
        let info = try #require(try await client.loginPageInfo())
        #expect(info.hasPasswordForm && !info.standardLoginDisabled)
        #expect(info.oauthProviders.isEmpty && !info.offersMagicLink)
        #expect(info.mailServer == .probablyNotConfigured, "the test server has no SMTP settings")
        let after = try await client.listBooks(offset: 0, limit: 1)
        #expect(after.total == before.total, "still signed in: the anonymous request sent no cookies and stored none")
        await finish()
    }

    @Test func enrichmentSources() async throws {
        let client = try await client()
        let books = try await client.listBooks(offset: 0, limit: 500).books
        let pride = try #require(books.first { $0.title == "Pride and Prejudice" })

        let details = try #require(try await client.bookDetails(uuid: pride.uuid))
        #expect(details.id == pride.id)
        #expect(Set(details.formats.map(\.format)).isSuperset(of: ["EPUB", "TXT"]))
        #expect(details.pubdate != nil)
        #expect(details.rating != nil)
        #expect(try await client.bookDetails(uuid: "00000000-0000-0000-0000-000000000000") == nil)

        var opds: [OPDSBookEntry] = []
        var offset = 0
        while true {
            let page = try await client.opdsBooks(offset: offset)
            if page.entryCount == 0 { break }
            opds += page.books
            offset += page.entryCount
        }
        let nonArchived = books.filter { !$0.isArchived }
        #expect(Set(opds.compactMap(\.bookID)) == Set(nonArchived.map(\.id)))
        let opdsPride = try #require(opds.first { $0.bookID == pride.id })
        #expect((opdsPride.uuid == pride.uuid) == !ContractEnvironment.usesJSONAPI, "CWA 5 lists books under a stand-in")
        #expect(RemoteBook.isPlaceholderUUID(pride.uuid) == ContractEnvironment.usesJSONAPI)
        #expect(opdsPride.formats.contains { $0.format == "EPUB" && ($0.size ?? 0) > 0 })

        let form = try await client.editForm(bookID: pride.id)
        #expect(form.identifiers.contains { $0.type == "isbn" })
        await finish()
    }

    @Test func shelves() async throws {
        let client = try await client()
        let shelves = try await client.shelves()
        let detective = try #require(shelves.first { $0.kind == .regular && $0.name == "Detective Fiction" })
        #expect(detective.isPublic)
        #expect(shelves.contains { $0.kind == .regular && $0.name == "Editor Picks" })
        // CWA 5 names its built-in magic shelves in the account's language.
        #expect(shelves.contains { $0.kind == .magic && ($0.name == "Recently Added" || ContractEnvironment.usesJSONAPI) } == (ContractEnvironment.expectedVersion.product != .calibreWeb))
        let books = try await client.shelfBooks(detective)
        #expect(books.count == 6)
        #expect(books.allSatisfy { $0.bookID != nil })
        await finish()
    }

    @Test func coversAndDownloadsWithTheSession() async throws {
        let client = try await client()
        let books = try await client.listBooks(offset: 0, limit: 500).books
        let withCover = try #require(books.first { $0.hasCover })
        let cover = client.authorizedRequest(for: client.coverURL(bookID: withCover.id, resolution: .small))
        let coverResponse = try await client.session.send(HTTPRequest(path: "/cover/\(withCover.id)/sm", expects: .any))
        #expect(coverResponse.statusCode == 200)
        #expect(coverResponse.contentType.hasPrefix("image/"))
        #expect(cover.value(forHTTPHeaderField: "User-Agent") == "Colophon-ContractTests/1")

        let pride = try #require(books.first { $0.title == "Pride and Prejudice" })
        let download = try await client.session.send(HTTPRequest(
            path: "/download/\(pride.id)/epub", expects: .any, headers: ["Range": "bytes=0-3"]
        ))
        #expect(download.statusCode == 206)
        #expect(download.body.count == 4)
        await finish()
    }

    @Test func coverDataAndStreamedDownload() async throws {
        let client = try await client()
        let books = try await client.listBooks(offset: 0, limit: 500).books
        let withCover = try #require(books.first { $0.hasCover })
        let data = try await client.coverData(bookID: withCover.id, resolution: .small)
        #expect(data.count > 100)
        let withoutCover = try #require(books.first { !$0.hasCover })
        if ContractEnvironment.expectedVersion.product == .calibreWeb {
            // Its placeholder is a JPEG that cannot be told from a cover.
            #expect(try await client.coverData(bookID: withoutCover.id, resolution: .small).starts(with: [0xFF, 0xD8]))
        } else {
            await #expect(throws: CWAError.self) { try await client.coverData(bookID: withoutCover.id, resolution: .small) }
        }

        let pride = try #require(books.first { $0.title == "Pride and Prejudice" })
        let progress = ProgressLog()
        let book = try await client.downloadBook(bookID: pride.id, format: "EPUB", fallbackName: pride.title) { received, expected in
            progress.add(received, expected)
        }
        defer { try? FileManager.default.removeItem(at: book.fileURL.deletingLastPathComponent()) }
        #expect(book.byteCount > 10_000)
        #expect(book.fileURL.pathExtension == "epub")
        let header = try FileHandle(forReadingFrom: book.fileURL).read(upToCount: 2)
        #expect(header == Data("PK".utf8), "an EPUB is a zip file")
        #expect(progress.maxReceived == book.byteCount, "progress reached the full size (got \(progress.maxReceived) of \(book.byteCount))")
        #expect(progress.callCount > 1, "intermediate progress was reported (\(progress.callCount) calls)")
        await finish()
    }
}

/// Collects download progress from any thread.
final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var received: Int64 = 0
    private var calls = 0
    func add(_ value: Int64, _ expected: Int64?) { lock.withLock { received = max(received, value); calls += 1 } }
    var callCount: Int { lock.withLock { calls } }
    var maxReceived: Int64 { lock.withLock { received } }
}
