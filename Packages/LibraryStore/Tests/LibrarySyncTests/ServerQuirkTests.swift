import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import LibrarySync

/// Every CWA 4.0.8 bug the pipeline works around, tested with the bug present (4.0.8) and with a
/// later server that fixed it: the outcome must be right either way, decided by what the server
/// is observed to do (the re-read), not by its version.
@Suite("server quirks, present and fixed")
struct ServerQuirkTests {
    static let both: [FakeEditingServer.Quirks] = [.cwa408, .fixed]

    func make(_ books: [FakeEditingServer.Book], quirks: FakeEditingServer.Quirks) throws -> (FakeEditingServer, BookEditor, LibraryStore) {
        let server = FakeEditingServer(books: books)
        server.quirks = quirks
        let store = try LibraryStore.inMemory()
        try store.upsertBooks(books.map { BookInput(server.listing($0)) })
        return (server, BookEditor(remote: server, store: store), store)
    }

    static func label(_ quirks: FakeEditingServer.Quirks) -> String {
        quirks.formTruncatesHalfStars ? "4.0.8" : "fixed"
    }

    // MARK: - Read and archived state

    /// Through the toggle routes (the default): every start and target, both server kinds.
    @Test(arguments: both, [false, true])
    func readStateThroughTheToggleRoutes(quirks: FakeEditingServer.Quirks, target: Bool) async throws {
        for start in [false, true] {
            let (server, editor, _) = try make([FakeEditingServer.gatsby()], quirks: quirks)
            server.update(25) { $0.isRead = start; $0.hasReadRecord = start }
            let result = try await editor.set(.read, to: target, bookID: 25, titleHints: [])
            #expect(result == (start == target ? .alreadySet : .changed), "\(Self.label(quirks)) \(start)→\(target)")
            #expect(server.book(25).isRead == target)
            #expect(server.writes == (start == target ? [] : ["toggleRead"]))
        }
    }

    /// A server without the toggle routes: the value routes are used, and because a value is sent
    /// only when the state differs, 4.0.8's toggling value routes and a fixed server agree. A
    /// never-read book asked to be unread sends nothing (4.0.8 would mark it read).
    @Test(arguments: both)
    func stateThroughTheValueRoutesWhenTheToggleRoutesAreMissing(quirks: FakeEditingServer.Quirks) async throws {
        for flag in [BookFlag.read, .archived] {
            for start in [false, true] {
                for target in [false, true] {
                    let (server, editor, store) = try make([FakeEditingServer.gatsby()], quirks: quirks)
                    server.hasToggleRoutes = false
                    server.capabilities = ServerCapabilities(serverVersion: "CWA/v4.1.0", toggleRoutes: false)
                    server.update(25) { book in
                        if flag == .read { book.isRead = start; book.hasReadRecord = start } else { book.isArchived = start }
                    }
                    let result = try await editor.set(flag, to: target, bookID: 25, titleHints: [])
                    let label = "\(Self.label(quirks)) \(flag) \(start)→\(target)"
                    #expect(result == (start == target ? .alreadySet : .changed), "\(label)")
                    let now = flag == .read ? server.book(25).isRead : server.book(25).isArchived
                    #expect(now == target, "\(label)")
                    let route = flag == .read ? "read_status" : "is_archived"
                    #expect(server.writes == (start == target ? [] : [route]), "\(label): \(server.writes)")
                    let stored = try #require(try store.bookState(id: 25))
                    #expect((flag == .read ? stored.isRead : stored.isArchived) == target, "\(label)")
                }
            }
        }
    }

    /// The fake really has the 4.0.8 bug: sending "False" blindly would be wrong.
    @Test func theValueRoutesToggleOn408() async throws {
        let (server, _, _) = try make([FakeEditingServer.gatsby()], quirks: .cwa408)
        try await server.editBookState(.isArchived, bookID: 25, value: false)
        #expect(server.book(25).isArchived, "4.0.8 archives a book it is told to unarchive")
        try await server.editBookState(.readStatus, bookID: 25, value: false)
        #expect(server.book(25).isRead, "4.0.8 marks a never-read book read on “False”")
    }

    /// Without the capability probe's answer the toggle routes are tried; a server that lacks them
    /// fails the change visibly (nothing is guessed).
    @Test func missingToggleRoutesWithoutTheProbeFailVisibly() async throws {
        let (server, editor, _) = try make([FakeEditingServer.gatsby()], quirks: .fixed)
        server.hasToggleRoutes = false
        await #expect(throws: CWAError.server(status: 404, message: nil)) {
            try await editor.set(.read, to: true, bookID: 25, titleHints: [])
        }
        #expect(!server.book(25).isRead)
    }

    // MARK: - First description

    /// The form commits a first description on 4.0.8 and on a fixed server alike; the
    /// single-field route (which leaves it uncommitted on 4.0.8) is never used for it.
    @Test(arguments: both)
    func aFirstDescriptionIsSavedEitherWay(quirks: FakeEditingServer.Quirks) async throws {
        var book = FakeEditingServer.gatsby()
        book.comments = nil
        let (server, editor, _) = try make([book], quirks: quirks)
        let base = try await editor.load(bookID: 25, titleHints: []).metadata
        var edited = base
        edited.comments = "<p>Long Island, 1922.</p>"
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields == [.comments: .saved], "\(Self.label(quirks))")
        #expect(report.unexpectedChanges.isEmpty, "\(report.unexpectedChanges)")
        #expect(!server.writes.contains("comments"))
        #expect(server.uncommittedComments.isEmpty)
        #expect(server.book(25).comments == "<p>Long Island, 1922.</p>")
        #expect(server.book(25).rating == 7 && server.book(25).authorSort == "Fitzgerald, F. Scott")
    }

    /// Changing an existing description keeps the single-field route on both.
    @Test(arguments: both)
    func anExistingDescriptionUsesTheSingleFieldRoute(quirks: FakeEditingServer.Quirks) async throws {
        let (server, editor, _) = try make([FakeEditingServer.gatsby()], quirks: quirks)
        let base = try await editor.load(bookID: 25, titleHints: []).metadata
        var edited = base
        edited.comments = "<p>West Egg.</p>"
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields == [.comments: .saved])
        #expect(server.writes == ["comments"])
    }

    // MARK: - Full-form round trip

    /// A half-star book: 4.0.8's form shows "3", a fixed server's "3.5". Both are understood, the
    /// true rating is sent, and the book keeps its half star.
    @Test(arguments: both)
    func aHalfStarBookKeepsItsRatingThroughTheForm(quirks: FakeEditingServer.Quirks) async throws {
        let (server, editor, _) = try make([FakeEditingServer.gatsby()], quirks: quirks)
        #expect(server.form(server.book(25)).value(of: "rating") == (quirks.formTruncatesHalfStars ? "3" : "3.5"))
        let base = try await editor.load(bookID: 25, titleHints: []).metadata
        var edited = base
        edited.pubdate = PublicationDate(year: 1925, month: 4, day: 11)
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields == [.pubdate: .saved], "\(Self.label(quirks)): \(report.fields)")
        #expect(report.unexpectedChanges.isEmpty)
        #expect(server.book(25).rating == 7)
        #expect(server.writes == ["form"], "the true rating is sent, so nothing needs repairing: \(server.writes)")
    }

    /// A custom author sort: 4.0.8's form recomputes it and the pipeline repairs it; a fixed
    /// server keeps it and nothing is repaired. The outcome is the same.
    @Test(arguments: both)
    func aCustomAuthorSortSurvivesTheForm(quirks: FakeEditingServer.Quirks) async throws {
        var book = FakeEditingServer.gatsby()
        book.authorSort = "Fitzgerald, Francis Scott"
        let (server, editor, _) = try make([book], quirks: quirks)
        let base = try await editor.load(bookID: 25, titleHints: []).metadata
        var edited = base
        edited.identifiers.append(BookIdentifier(type: "goodreads", value: "4671"))
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields == [.identifiers: .saved])
        #expect(report.unexpectedChanges.isEmpty)
        #expect(server.book(25).authorSort == "Fitzgerald, Francis Scott")
        #expect(server.writes == (quirks.formRecomputesAuthorSort ? ["form", "author_sort"] : ["form"]))
    }

    /// A tag with a comma: the form text cannot say whether a comma separates two tags, so the
    /// form is refused for such a book on every server (over-cautious on a fixed one, never
    /// damaging). Single-field changes still go through.
    @Test(arguments: both)
    func aCommaTagBookIsNeverSentThroughTheForm(quirks: FakeEditingServer.Quirks) async throws {
        let (server, editor, _) = try make([FakeEditingServer.hound()], quirks: quirks)
        let base = try await editor.load(bookID: 10, titleHints: []).metadata
        var edited = base
        edited.pubdate = PublicationDate(year: 1902, month: 4, day: 2)
        edited.rating = 9
        let report = await editor.save(bookID: 10, base: base, edited: edited)
        #expect(report.fields[.rating] == .saved)
        #expect(report.fields[.pubdate]?.isFailure == true)
        #expect(!server.writes.contains("form"))
        #expect(server.book(10).tags.contains("Holmes, Sherlock"))
    }

    /// The fake's fixed form really keeps a comma tag sent back unchanged (so the refusal above
    /// is a choice, not forced by the fake).
    @Test func theFixedFakeKeepsCommaTags() async throws {
        let (server, _, _) = try make([FakeEditingServer.hound()], quirks: .fixed)
        let form = server.form(server.book(10))
        _ = try await server.submitEditForm(EditFormSubmission(bookID: 10, fields: form.fields))
        #expect(server.book(10).tags.contains("Holmes, Sherlock"))
        server.quirks = .cwa408
        _ = try await server.submitEditForm(EditFormSubmission(bookID: 10, fields: server.form(server.book(10)).fields))
        #expect(!server.book(10).tags.contains("Holmes, Sherlock"), "4.0.8 splits it")
    }
}

/// CWA 5 lists books without their uuids: they come under a stand-in until the OPDS feed tells.
@Suite("stand-in uuids (CWA 5)")
struct PlaceholderUUIDTests {
    static func book(_ uuid: String, added: TimeInterval = 1_000) -> BookInput {
        BookInput(id: 7, uuid: uuid, title: "Emma", titleSort: "Emma", authors: ["Jane Austen"], authorSort: "Austen, Jane", series: nil,
                  seriesIndex: nil, tags: [], publishers: [], languages: [], comments: nil, hasCover: false, isbn: nil,
                  dateAdded: Date(timeIntervalSince1970: added), path: "", isArchived: false, isRead: false, fileCount: 1, customColumns: [])
    }

    func uuid(_ store: LibraryStore) throws -> String? { try store.books(ids: [7]).first?.uuid }

    @Test func bothPackagesUseTheSamePrefix() {
        #expect(BookInput.placeholderUUIDPrefix == RemoteBook.placeholderUUIDPrefix)
    }

    @Test func theFeedsUUIDReplacesTheStandInAndStays() throws {
        let store = try LibraryStore.inMemory()
        let standIn = BookInput.placeholderUUIDPrefix + "7-1"
        try store.upsertBooks([Self.book(standIn)])
        #expect(try uuid(store) == standIn)
        try store.applyEnrichment([EnrichmentInput(bookID: 7, source: .opds, pubdate: nil, formats: [], uuid: "real")])
        #expect(try uuid(store) == "real")
        try store.upsertBooks([Self.book(standIn)])
        #expect(try uuid(store) == "real", "the next listing does not undo it")
        try store.applyEnrichment([EnrichmentInput(bookID: 7, source: .opds, pubdate: nil, formats: [], uuid: "other")])
        #expect(try uuid(store) == "real", "only a stand-in is replaced")
    }

    @Test func anotherBookUnderTheSameNumberGetsItsOwnStandIn() throws {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks([Self.book("real")])
        try store.upsertBooks([Self.book(BookInput.placeholderUUIDPrefix + "7-2", added: 2_000)])
        #expect(try uuid(store) == BookInput.placeholderUUIDPrefix + "7-2")
    }
}
