import Foundation
import Testing
@testable import CWAClient

/// Library shapes (release plan 1.5, docs/COMPATIBILITY.md "Library shapes") against a disposable
/// server seeded by `test-server/shapes.py`. Opt-in: `CWA_CONTRACT_SHAPES=1`, the usual
/// `CWA_CONTRACT_*` settings, and for the restricted account the lines `shapes.py accounts` prints.
/// The custom-column check reads the library database through `docker exec` on
/// `COLOPHON_CWA_CONTAINER` (a matrix container; never the everyday server).
@Suite(
    "CWA library shapes contract (disposable shapes server)",
    .serialized,
    .enabled(if: ShapesServer.isConfigured, "set CWA_CONTRACT_SHAPES=1 and seed test-server/shapes.py")
)
struct CWAShapesContractTests {
    func client() async throws -> CWAClient {
        try await ContractContext.shared.client()
    }

    /// Every book on the server, by uuid (pages of 500).
    func listing(_ client: CWAClient) async throws -> (books: [String: RemoteBook], total: Int) {
        var books: [String: RemoteBook] = [:]
        var offset = 0
        var total = 0
        repeat {
            let page = try await client.listBooks(offset: offset, limit: 500)
            total = page.total
            for book in page.books { books[book.uuid] = book }
            offset += page.books.count
            if page.books.isEmpty { break }
        } while offset < total
        return (books, total)
    }

    func shape(_ key: String, _ books: [String: RemoteBook]) throws -> RemoteBook {
        try #require(books["colophon-shape-\(key)"], "shape \(key) is not seeded")
    }

    // MARK: Comma tags at scale

    /// The 300 comma-tag books: the OPDS pass reads each tag whole, and the listing's joined
    /// string splits back into the same tags.
    @Test func commaTagsAtScale() async throws {
        let client = try await client()
        var feed: [String: [String]] = [:]
        var offset = 0
        for _ in 0..<50 {
            let page = try await client.opdsBooks(offset: offset)
            for entry in page.books where entry.uuid.hasPrefix("colophon-shape-comma-") { feed[entry.uuid] = entry.tags }
            guard page.hasNextLink, page.entryCount > 0 else { break }
            offset += page.entryCount
        }
        #expect(feed.count == 300)
        let tagged = feed.values.filter { $0.contains { $0.contains(", ") } }
        #expect(tagged.count == 300, "every comma book has a tag with a comma")
        let books = try await listing(client).books
        var mismatches: [String] = []
        for (uuid, tags) in feed where Set(books[uuid]?.tags ?? []) != Set(tags) {
            mismatches.append("\(uuid): listing \(books[uuid]?.tags ?? []) feed \(tags)")
        }
        #expect(mismatches.isEmpty, "\(mismatches.prefix(5))")
        await ContractContext.shared.saveCookies()
    }

    // MARK: Comics, PDF, non-Latin names, long titles

    @Test func downloadsOfEveryShape() async throws {
        let client = try await client()
        let books = try await listing(client).books
        let cases: [(key: String, format: String, name: String?, magic: [UInt8])] = [
            ("comic-cbz", "CBZ", "Shape Comic CBZ - Shape Artist.cbz", [0x50, 0x4B]),
            ("comic-cbr", "CBR", "Shape Comic CBR - Shape Artist.cbr", [0x50, 0x4B]),
            ("pdf-only", "PDF", "Shape PDF Only - Shape Author.pdf", Array("%PDF".utf8)),
            ("script-ja", "EPUB", "吾輩は猫である - 夏目漱石.epub", [0x50, 0x4B]),
            ("script-ar", "EPUB", "ألف ليلة وليلة - نجيب محفوظ.epub", [0x50, 0x4B]),
            ("long-title", "EPUB", nil, [0x50, 0x4B]),
            ("many-formats", "AZW3", nil, []),
        ]
        for item in cases {
            let book = try shape(item.key, books)
            let file = try await client.downloadBook(bookID: book.id, format: item.format, fallbackName: book.title)
            defer { try? FileManager.default.removeItem(at: file.fileURL.deletingLastPathComponent()) }
            let name = file.fileURL.lastPathComponent
            if let expected = item.name { #expect(name == expected, "\(item.key)") }
            #expect(name.utf8.count <= 200 && name.lowercased().hasSuffix("." + item.format.lowercased()), "\(item.key): \(name)")
            #expect(file.byteCount > 0)
            let head = try Data(contentsOf: file.fileURL).prefix(item.magic.count)
            #expect(Array(head) == item.magic, "\(item.key)")
        }
        await ContractContext.shared.saveCookies()
    }

    // MARK: Custom columns CWA does not show

    /// `#shelfseries` (series-like) and `#summary` (composite) are on no page or route; a no-op
    /// full-form save of their book must leave them as they are in the library database.
    @Test func aFullFormSaveLeavesHiddenColumnsAlone() async throws {
        let client = try await client()
        let books = try await listing(client).books
        let book = try shape("custom", books)
        let before = try ShapesServer.shelfSeries(bookUUID: book.uuid)
        #expect(before == "Side Stories [2.5]")
        let snapshot = try await client.snapshot(bookID: book.id, titleHints: [book.title], includeForm: true)
        let form = try #require(snapshot.form)
        #expect(!form.fields.contains { $0.value.contains("Side Stories") })
        let plan = try FullFormProtector.plan(form: form, current: snapshot.metadata, change: FullFormChange()).get()
        let response = try await client.submitEditForm(plan.submission)
        #expect(response.errors.isEmpty, "\(response.errors)")
        let after = try await client.snapshot(bookID: book.id, titleHints: [book.title], includeForm: false)
        #expect(MetadataComparison.differences(expected: plan.expected, observed: after.metadata).isEmpty)
        #expect(try ShapesServer.shelfSeries(bookUUID: book.uuid) == before)
        await ContractContext.shared.saveCookies()
    }

    // MARK: Restricted account

    @Test(.enabled(if: ContractEnvironment.settings?.restricted != nil, "set CWA_CONTRACT_RESTRICTED_* (shapes.py accounts)"))
    func aRestrictedAccount() async throws {
        let editor = try await client()
        let all = try await listing(editor)
        let restricted = try await ContractContext.restricted.client()
        let seen = try await listing(restricted)
        #expect(seen.total == all.total - 2, "the denied tag hides two books")
        #expect(!seen.books.keys.contains { $0.hasPrefix("colophon-shape-restricted") })
        let info = try await restricted.serverInfo(sampleBookID: try shape("pdf-only", all.books).id)
        #expect(info.permissions.canDownload == false)
        #expect(!info.permissions.canEdit && !info.permissions.canUpload && !info.permissions.isAdmin)
        await #expect(throws: CWAError.forbidden) {
            _ = try await restricted.downloadBook(bookID: try shape("pdf-only", all.books).id, format: "PDF", fallbackName: "x")
        }
        await ContractContext.restricted.saveCookies()
        await ContractContext.shared.saveCookies()
    }

    // MARK: Anonymous browsing (either setting)

    /// Whether or not the server lets guests browse, the listing the sync starts with redirects a
    /// request without a session to the sign-in page: a lost session is never read as the Guest's.
    @Test func theListingNeverAnswersWithoutASession() async throws {
        let client = try await client()
        let response = try await client.session.sendWithoutSession(HTTPRequest(
            path: "/ajax/listbooks", query: [URLQueryItem(name: "limit", value: "1")], auth: .anonymous, expects: .json))
        #expect(response.isRedirect)
        #expect(ResponseClassifier.isLoginRedirect(response, configuration: client.session.configuration))
    }
}

/// The shapes server's settings and its library database.
enum ShapesServer {
    static let isConfigured = ProcessInfo.processInfo.environment["CWA_CONTRACT_SHAPES"] == "1" && ContractEnvironment.isAvailable

    /// `#shelfseries` of a book as "value [index]", read from metadata.db in the container.
    static func shelfSeries(bookUUID: String) throws -> String? {
        guard let container = ProcessInfo.processInfo.environment["COLOPHON_CWA_CONTAINER"],
              container.hasPrefix("colophon-cwa-matrix-")
        else { throw ShapesError.noContainer }
        let script = """
            import sqlite3,sys
            c=sqlite3.connect('file:/calibre-library/metadata.db?mode=ro',uri=True)
            n=c.execute("select id from custom_columns where label='shelfseries'").fetchone()[0]
            r=c.execute(f"select v.value, l.extra from books b join books_custom_column_{n}_link l on l.book=b.id join custom_column_{n} v on v.id=l.value where b.uuid=?",(sys.argv[1],)).fetchone()
            print('' if r is None else '%s [%g]' % r)
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["docker", "exec", container, "python3", "-c", script, bookUUID]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (environment["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ShapesError.query(process.terminationStatus) }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    enum ShapesError: Error {
        case noContainer
        case query(Int32)
    }
}
