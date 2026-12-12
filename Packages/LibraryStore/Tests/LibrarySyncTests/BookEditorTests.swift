import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import LibrarySync

/// The save pipeline against a fake CWA with the real server's quirks.
@Suite("book editor")
struct BookEditorTests {
    let server: FakeEditingServer
    let store: LibraryStore
    let editor: BookEditor

    init() throws {
        server = FakeEditingServer(books: [FakeEditingServer.gatsby(), FakeEditingServer.hound()])
        store = try LibraryStore.inMemory()
        try store.upsertBooks([server.listing(server.book(25)), server.listing(server.book(10))].map(BookInput.init))
        editor = BookEditor(remote: server, store: store)
    }

    func base(_ id: Int) async throws -> BookMetadata {
        try await editor.load(bookID: id, titleHints: []).metadata
    }

    @Test func changeDetectionAndOrder() throws {
        let base = FakeEditingServer.gatsby()
        let snapshot = BookSnapshot(listing: server.listing(base), details: nil, form: nil).metadata
        var edited = snapshot
        edited.tags = ["Jazz Age", "Classics", "American Literature"]
        edited.comments = "<p>Long Island, 1922.</p>\n"
        #expect(EditableField.changes(from: snapshot, to: edited).isEmpty, "reordered tags and whitespace are not changes")
        edited.rating = 9
        edited.title = "Gatsby"
        edited.series = "Jazz"
        edited.pubdate = PublicationDate(year: 1925, month: 1, day: 1)
        #expect(EditableField.changes(from: snapshot, to: edited) == [.title, .series, .seriesIndex, .rating, .pubdate])
        edited.series = nil
        edited.seriesIndex = 3
        #expect(!EditableField.changes(from: snapshot, to: edited).contains(.seriesIndex))
    }

    @Test func savesOnlyChangedFieldsAndVerifies() async throws {
        let base = try await base(25)
        var edited = base
        edited.title = "The Great Gatsby (Annotated)"
        edited.tags.append("Long Island")
        edited.rating = 9
        let progress = ProgressLog()
        let report = await editor.save(bookID: 25, base: base, edited: edited) { progress.record($0, $1) }
        #expect(report.allSaved)
        #expect(report.fields == [.title: .saved, .tags: .saved, .rating: .saved])
        #expect(report.unexpectedChanges.isEmpty)
        #expect(server.writes == ["title", "tags", "rating"])
        #expect(progress.states(of: .tags) == [.pending, .saving, .saved])
        let stored = try #require(try store.bookDetail(id: 25))
        #expect(stored.item.title == "The Great Gatsby (Annotated)")
        #expect(stored.tags.map(\.name).contains("Long Island"))
        #expect(stored.item.rating == 9)
        #expect(stored.lastModified == server.book(25).lastModified)
        // Untouched fields are exactly as before.
        let after = server.book(25)
        #expect(after.pubdate == base.pubdate && after.comments == base.comments && after.identifiers == base.identifiers)
        #expect(after.authorSort == "Fitzgerald, F. Scott")
    }

    /// A book with no description and nothing that stops the full form.
    func editorForABookWithoutDescription() throws -> (FakeEditingServer, BookEditor) {
        var book = FakeEditingServer.gatsby()
        book.comments = nil
        let server = FakeEditingServer(books: [book])
        let store = try LibraryStore.inMemory()
        try store.upsertBooks([BookInput(server.listing(book))])
        return (server, BookEditor(remote: server, store: store))
    }

    /// CWA 4.0.8 answers 500 to a first description on the single-field route and leaves it
    /// uncommitted (the form shows it, the listing does not). Seen on the owner's server as
    /// "Saved 3 of 4. Not saved: Identifiers … the server's edit form shows the description as
    /// “…” but the book has “”" after Fetch Metadata.
    @Test func aFirstDescriptionIsSavedThroughTheFormWithTheIdentifiers() async throws {
        let (server, editor) = try editorForABookWithoutDescription()
        let base = try await editor.load(bookID: 25, titleHints: []).metadata
        var edited = base
        edited.publisher = "Head of Zeus"
        edited.comments = "<p>\"Wildly imaginative.\"</p>"
        edited.identifiers = [BookIdentifier(type: "isbn", value: "9781784971564"), BookIdentifier(type: "ibdb", value: "3575779b")]
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields == [.publisher: .saved, .comments: .saved, .identifiers: .saved])
        #expect(report.unexpectedChanges.isEmpty)
        #expect(!server.writes.contains("comments"), "the single-field route is never used for a first description: \(server.writes)")
        #expect(server.writes.filter { $0 == "form" }.count == 1, "one form post carries the description and the identifiers")
        #expect(server.uncommittedComments.isEmpty)
        let after = server.book(25)
        #expect(after.comments == "<p>\"Wildly imaginative.\"</p>")
        #expect(after.identifiers == edited.identifiers)
        #expect(after.publisher == "Head of Zeus")
        #expect(after.rating == 7 && after.authorSort == "Fitzgerald, F. Scott", "the form's side effects are repaired")
    }

    @Test func aFirstDescriptionAloneGoesThroughTheForm() async throws {
        let (server, editor) = try editorForABookWithoutDescription()
        let base = try await editor.load(bookID: 25, titleHints: []).metadata
        var edited = base
        edited.comments = "<p>Long Island, 1922.</p>"
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields == [.comments: .saved])
        #expect(!server.writes.contains("comments"))
        #expect(server.book(25).comments == "<p>Long Island, 1922.</p>")
        #expect(server.book(25).identifiers == FakeEditingServer.gatsby().identifiers, "identifiers are sent back unchanged")
    }

    /// What an older build leaves behind: the description pending on the server (the form shows
    /// it, the listing does not). Sending it again would break the server's session, so nothing
    /// is sent.
    @Test func aDescriptionTheServerLeftHalfSavedIsNotSentAgain() async throws {
        let (server, editor) = try editorForABookWithoutDescription()
        let base = try await editor.load(bookID: 25, titleHints: []).metadata
        _ = try? await server.editField(.comments, bookID: 25, value: "<p>Half saved.</p>", recomputeSort: true)
        #expect(server.uncommittedComments[25] == "<p>Half saved.</p>")
        #expect(server.book(25).comments == nil)
        var edited = base
        edited.comments = "<p>Half saved.</p>"
        edited.identifiers = [BookIdentifier(type: "isbn", value: "9781447297574")]
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        for field in [EditableField.comments, .identifiers] {
            let refused = if case .failed(let message) = report.fields[field] { message.contains("edit form shows the description") } else { false }
            #expect(refused, "\(field): \(String(describing: report.fields[field]))")
        }
        #expect(server.writes == ["comments"], "only the older build's attempt: \(server.writes)")
    }

    @Test func changingAnExistingDescriptionKeepsTheSingleFieldRoute() async throws {
        let base = try await base(25)
        var edited = base
        edited.comments = "<p>West Egg.</p>"
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields == [.comments: .saved])
        #expect(server.writes == ["comments"])
    }

    @Test func aFirstDescriptionIsRefusedWhenTheFormWouldDamageTheBook() async throws {
        let base = try await base(10) // has the tag "Holmes, Sherlock"
        var edited = base
        edited.comments = "<p>A hound on the moor.</p>"
        let report = await editor.save(bookID: 10, base: base, edited: edited)
        let refused = if case .failed(let message) = report.fields[.comments] { message.contains("contains a comma") } else { false }
        #expect(refused, "\(String(describing: report.fields[.comments]))")
        #expect(server.writes.isEmpty, "nothing is sent, so nothing is left half saved")
        #expect(server.book(10).comments == nil)
    }

    @Test func aRejectedFieldFailsAloneWithTheServerMessage() async throws {
        let base = try await base(25)
        var edited = base
        edited.languages = ["French"]
        edited.publisher = "Penguin"
        server.failures["languages"] = .rejected("Invalid languages in request: french")
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields[.publisher] == .saved)
        #expect(report.fields[.languages] == .failed("Invalid languages in request: french"))
        #expect(report.failedFields == [.languages])
    }

    @Test func aLanguageTheServerDoesNotKnowIsNeverSent() async throws {
        // CWA would keep "French", drop "Klingon" and report it: a half-saved field. With only
        // unknown names it would clear the languages.
        let base = try await base(25)
        for languages in [["French", "Klingon"], ["Klingon"], ["Französisch"]] {
            var edited = base
            edited.languages = languages
            let report = await editor.save(bookID: 25, base: base, edited: edited)
            guard case .failed(let message) = report.fields[.languages] else {
                Issue.record("\(languages) should be refused: \(String(describing: report.fields[.languages]))"); continue
            }
            #expect(message.contains("does not know"), "\(message)")
            #expect(!server.writes.contains("languages"), "nothing is sent")
            #expect(server.book(25).languages == ["English"])
        }
    }

    @Test func aShortenedLanguageNameIsRefusedWithTheServersSpelling() async throws {
        server.knownLanguages = ["Deutsch", "Englisch", "Spanisch; Kastilianisch", "Spanisch; Altkastilisch"]
        server.update(25) { $0.languages = ["Englisch"] }
        let base = try await base(25)
        var edited = base
        edited.languages = ["Spanisch"]
        var report = await editor.save(bookID: 25, base: base, edited: edited)
        // Two server names start with "Spanisch": no single suggestion.
        guard case .failed(let first) = report.fields[.languages] else { Issue.record("refused"); return }
        #expect(first.contains("does not know"))
        server.knownLanguages = ["Deutsch", "Englisch", "Lateinisch", "Spanisch; Kastilianisch"]
        report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields[.languages] == .failed("The server calls this language “Spanisch; Kastilianisch”. Choose that name instead of “Spanisch”."))
        edited.languages = ["englisch", "Spanisch; Kastilianisch"]
        report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields[.languages] == .saved, "names are matched without regard to case, like the server")
        #expect(server.languageQueries.contains("englisch"))
        #expect(server.writes == ["languages"])
    }

    @Test func aLanguageCheckThatCannotReachTheServerSendsNothing() async throws {
        final class Offline: EditingRemote, @unchecked Sendable {
            let inner: FakeEditingServer
            init(_ inner: FakeEditingServer) { self.inner = inner }
            func snapshot(bookID: Int, titleHints: [String], includeForm: Bool) async throws -> BookSnapshot { try await inner.snapshot(bookID: bookID, titleHints: titleHints, includeForm: includeForm) }
            func book(id: Int, titleHints: [String]) async throws -> RemoteBook? { try await inner.book(id: id, titleHints: titleHints) }
            func editField(_ field: BookField, bookID: Int, value: String, recomputeSort: Bool) async throws -> FieldEditResult { try await inner.editField(field, bookID: bookID, value: value, recomputeSort: recomputeSort) }
            func editCustomColumn(key: String, bookID: Int, value: String) async throws -> FieldEditResult { try await inner.editCustomColumn(key: key, bookID: bookID, value: value) }
            func submitEditForm(_ submission: EditFormSubmission) async throws -> EditFormResponse { try await inner.submitEditForm(submission) }
            func toggleRead(bookID: Int) async throws { try await inner.toggleRead(bookID: bookID) }
            func toggleArchived(bookID: Int) async throws { try await inner.toggleArchived(bookID: bookID) }
            func editBookState(_ field: BookStateField, bookID: Int, value: Bool) async throws { try await inner.editBookState(field, bookID: bookID, value: value) }
            var capabilities: ServerCapabilities { inner.capabilities }
            func addBook(_ bookID: Int, toShelf shelfID: Int) async throws -> ShelfMembershipResult { try await inner.addBook(bookID, toShelf: shelfID) }
            func removeBook(_ bookID: Int, fromShelf shelfID: Int) async throws -> ShelfMembershipResult { try await inner.removeBook(bookID, fromShelf: shelfID) }
            func shelfFormOptions() async throws -> ShelfFormOptions { try await inner.shelfFormOptions() }
            func shelfSettings(shelfID: Int) async throws -> ShelfSettings { try await inner.shelfSettings(shelfID: shelfID) }
            func createShelf(_ settings: ShelfSettings) async throws -> Int { try await inner.createShelf(settings) }
            func updateShelf(_ shelfID: Int, settings: ShelfSettings) async throws { try await inner.updateShelf(shelfID, settings: settings) }
            func deleteShelf(_ shelfID: Int) async throws { try await inner.deleteShelf(shelfID) }
            func fetchShelves() async throws -> [RemoteShelf] { try await inner.fetchShelves() }
            func fetchShelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry] { try await inner.fetchShelfBooks(shelf) }
            func languageNames(matching query: String) async throws -> [String] { throw CWAError.unsupportedServer("no list") }
        }
        let editor = BookEditor(remote: Offline(server), store: store)
        let base = try await editor.load(bookID: 25, titleHints: []).metadata
        var edited = base
        edited.languages = ["French"]
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields[.languages]?.isFailure == true)
        #expect(server.writes.isEmpty)
    }

    @Test func aConcurrentServerChangeIsNotOverwritten() async throws {
        let base = try await base(25)
        server.update(25) { $0.title = "Changed Elsewhere" }
        var edited = base
        edited.title = "Mine"
        edited.rating = 10
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        guard case .failed(let message) = report.fields[.title] else { Issue.record("title should fail"); return }
        #expect(message.contains("Changed Elsewhere"))
        #expect(report.fields[.rating] == .saved)
        #expect(server.book(25).title == "Changed Elsewhere")
        #expect(!server.writes.contains("title"))
    }

    @Test func commaAuthorsSurviveTheRoundTrip() async throws {
        // Phase 7: the fake stores "," as "|" and lists the stored form, like CWA.
        let base = try await base(25)
        var edited = base
        edited.authors = ["Martin Luther King, Jr.", "F. Scott Fitzgerald", "Du Bois, W. E. B."]
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.allSaved, "verification compares the parsed listing: \(report.fields)")
        #expect(report.unexpectedChanges.isEmpty)
        #expect(server.book(25).authors == edited.authors)
        let stored = try #require(try store.bookDetail(id: 25))
        #expect(stored.authors.map(\.name) == edited.authors)
        // Loading again shows exactly what was saved: nothing to change, nothing re-sent.
        let again = try await self.base(25)
        #expect(again.authors == edited.authors)
        #expect(EditableField.changes(from: again, to: edited).isEmpty)
    }

    @Test func valuesTheServerWouldMangleAreRefusedBeforeWriting() async throws {
        let base = try await base(25)
        var edited = base
        edited.tags = ["Classics", "Fitzgerald, F. Scott"]
        edited.authors = ["Tom & Jerry"]
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        guard case .failed(let tags) = report.fields[.tags], case .failed(let authors) = report.fields[.authors] else {
            Issue.record("both should be refused"); return
        }
        #expect(tags.contains("comma"))
        #expect(authors.contains("&"))
        #expect(server.writes.isEmpty)
    }

    @Test func namesThatWouldRenameOtherValuesAreRefused() async throws {
        let base = try await base(25)
        var edited = base
        edited.tags.append("mystery") // the hound has "Mystery"
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        guard case .failed(let message) = report.fields[.tags] else { Issue.record("should refuse"); return }
        #expect(message.contains("“Mystery”"))
        #expect(server.writes.isEmpty)
    }

    @Test func publicationDateThroughTheProtectedFullForm() async throws {
        server.update(25) { $0.authorSort = "Fitzgerald, Francis Scott" } // a custom sort the form would recompute
        let base = try await base(25)
        var edited = base
        edited.pubdate = PublicationDate(year: 1925, month: 4, day: 11)
        edited.identifiers.append(BookIdentifier(type: "goodreads", value: "4671"))
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields == [.pubdate: .saved, .identifiers: .saved])
        #expect(report.unexpectedChanges.isEmpty)
        #expect(server.writes == ["form", "author_sort"], "the recomputed author sort is repaired")
        let book = server.book(25)
        #expect(book.rating == 7, "half star preserved")
        #expect(book.authorSort == "Fitzgerald, Francis Scott")
        #expect(book.tags == ["American Literature", "Classics", "Jazz Age"])
        #expect(try store.bookDetail(id: 25)?.identifiers.count == 2)
    }

    @Test func theFullFormIsRefusedForABookWithACommaTag() async throws {
        let base = try await base(10)
        var edited = base
        edited.pubdate = nil
        edited.rating = 10
        let report = await editor.save(bookID: 10, base: base, edited: edited)
        #expect(report.fields[.rating] == .saved, "single-field changes still go through")
        guard case .failed(let message) = report.fields[.pubdate] else { Issue.record("pubdate should be refused"); return }
        #expect(message.contains("Holmes, Sherlock"))
        #expect(!server.writes.contains("form"))
        #expect(server.book(10).tags.contains("Holmes, Sherlock"))
    }

    @Test func forbiddenStopsTheSave() async throws {
        let base = try await base(25)
        server.failures["title"] = .forbidden
        var edited = base
        edited.title = "X"
        edited.tags = ["Y"]
        edited.pubdate = nil
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.failedFields == [.title, .tags, .pubdate])
        #expect(server.writes == ["title"])
    }

    @Test func aSessionThatEndedMidSaveIsNotReplayedAndTheReReadDecides() async throws {
        let base = try await base(25)
        server.failures["title"] = .sessionRenewed
        var edited = base
        edited.title = "X"
        edited.tags = ["Y"]
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(server.writes == ["title"], "the title was not sent again and nothing after it was sent")
        #expect(report.failedFields == [.title, .tags])
        guard case .failed(let message) = report.fields[.title] else {
            Issue.record("expected the title to fail: \(String(describing: report.fields[.title]))")
            return
        }
        #expect(message.contains("wasn’t sent"))
        #expect(server.book(25).title != "X")
        // Saving again (the session is back) works.
        let again = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(again.failedFields.isEmpty)
        #expect(server.book(25).title == "X")
    }

    @Test func otherChangesAfterTheSaveAreReported() async throws {
        let base = try await base(25)
        server.afterWrite = { route, book in if route == "rating" { book.publisher = "Somebody Else" } }
        var edited = base
        edited.rating = 2
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        #expect(report.fields[.rating] == .saved)
        #expect(report.unexpectedChanges.map(\.field) == ["publisher"])
        #expect(try store.bookDetail(id: 25)?.publishers.map(\.name) == ["Somebody Else"], "the store matches the server")
    }

    @Test func aFieldTheServerDidNotKeepFails() async throws {
        let base = try await base(25)
        server.afterWrite = { route, book in if route == "series" { book.series = nil } }
        var edited = base
        edited.series = "Jazz Age Novels"
        edited.seriesIndex = 1.5
        let report = await editor.save(bookID: 25, base: base, edited: edited)
        guard case .failed(let message) = report.fields[.series] else { Issue.record("series should fail"); return }
        #expect(message.contains("instead"))
    }

    // MARK: - Covers

    @Test func coverReplacementIsVerified() async throws {
        let before = server.book(25).lastModified
        let result = try await editor.replaceCover(bookID: 25, titleHints: [], source: .image(CoverImage(data: Data([0xFF, 0xD8]))))
        #expect(result.previousLastModified == before)
        #expect(result.lastModified == server.book(25).lastModified)
        #expect(server.book(25).rating == 7)
        #expect(try store.bookDetail(id: 25)?.lastModified == result.lastModified)
        await #expect(throws: CWAError.self) {
            try await editor.replaceCover(bookID: 10, titleHints: [], source: .url("https://example.org/c.jpg"))
        }
        #expect(!server.writes.contains("form") || server.writes.filter { $0 == "form" }.count == 1)
    }

    @Test func aRepairThatFailsIsReportedNotAssumed() async throws {
        server.update(25) { $0.authorSort = "Fitzgerald, Francis Scott" } // recomputed by the form
        server.failures["author_sort"] = .forbidden
        let result = try await editor.replaceCover(bookID: 25, titleHints: [], source: .image(CoverImage(data: Data([0xFF, 0xD8]))))
        #expect(result.discrepancies.map(\.field) == ["author sort"])
        #expect(result.discrepancies.first?.expected == "Fitzgerald, Francis Scott")

        server.failures = [:]
        server.update(25) { $0.authorSort = "Fitzgerald, Francis Scott" }
        let repaired = try await editor.replaceCover(bookID: 25, titleHints: [], source: .image(CoverImage(data: Data([0xFF, 0xD9]))))
        #expect(repaired.discrepancies.isEmpty, "a repair that worked is not reported")
        #expect(server.book(25).authorSort == "Fitzgerald, Francis Scott")
    }
}

@Suite("read and archived state")
struct BookStateTests {
    let server = FakeEditingServer(books: [FakeEditingServer.gatsby()])
    let store: LibraryStore
    let editor: BookEditor

    init() throws {
        store = try LibraryStore.inMemory()
        try store.upsertBooks([BookInput(server.listing(server.book(25)))])
        editor = BookEditor(remote: server, store: store)
    }

    @Test(arguments: [false, true], [false, true])
    func setsEveryStartingStateToEveryValue(start: Bool, target: Bool) async throws {
        server.update(25) { $0.isRead = start }
        let result = try await editor.set(.read, to: target, bookID: 25, titleHints: [])
        #expect(result == (start == target ? .alreadySet : .changed))
        #expect(server.book(25).isRead == target)
        #expect(server.writes == (start == target ? [] : ["toggleRead"]))
        #expect(try store.bookState(id: 25)?.isRead == target)
    }

    @Test func archivedToo() async throws {
        try await editor.set(.archived, to: true, bookID: 25, titleHints: [])
        #expect(server.book(25).isArchived)
        try await editor.set(.archived, to: true, bookID: 25, titleHints: [])
        #expect(server.writes == ["toggleArchived"])
    }

    @Test func anErrorAfterTheToggleIsVerifiedNotRetried() async throws {
        server.saveThenFail["toggleRead"] = .server(status: 500, message: nil)
        #expect(try await editor.set(.read, to: true, bookID: 25, titleHints: []) == .changed)
        #expect(server.writes == ["toggleRead"])
    }

    @Test func aToggleThatDidNotArriveThrowsWithoutRetrying() async throws {
        server.failures["toggleRead"] = .network(CWAError.NetworkFailure(code: -1001, description: "timed out"))
        await #expect(throws: CWAError.network(CWAError.NetworkFailure(code: -1001, description: "timed out"))) {
            try await editor.set(.read, to: true, bookID: 25, titleHints: [])
        }
        #expect(server.writes == ["toggleRead"])
        #expect(!server.book(25).isRead)
    }

    @Test func aToggleThatMetAnEndedSessionIsVerifiedNotReplayed() async throws {
        server.failures["toggleRead"] = .sessionRenewed
        await #expect(throws: CWAError.sessionRenewed) {
            try await editor.set(.read, to: true, bookID: 25, titleHints: [])
        }
        #expect(server.writes == ["toggleRead"])
        #expect(!server.book(25).isRead)
        #expect(try await editor.set(.read, to: true, bookID: 25, titleHints: []) == .changed)
        #expect(server.book(25).isRead)
    }

    @Test func forbiddenIsThrown() async throws {
        server.failures["toggleArchived"] = .forbidden
        await #expect(throws: CWAError.forbidden) {
            try await editor.set(.archived, to: true, bookID: 25, titleHints: [])
        }
    }
}

@Suite("shelf editor")
struct ShelfEditorTests {
    let server: FakeEditingServer
    let store: LibraryStore
    let shelves: ShelfEditor

    init() throws {
        server = FakeEditingServer(books: [FakeEditingServer.gatsby(), FakeEditingServer.hound()],
                                   shelves: [(RemoteShelf(id: 1, kind: .regular, name: "Detective Fiction", isPublic: true), [10])])
        store = try LibraryStore.inMemory()
        try store.upsertBooks([server.listing(server.book(25)), server.listing(server.book(10))].map(BookInput.init))
        try store.replaceShelves([ShelfInput(serverID: 1, kind: .regular, name: "Detective Fiction", isPublic: true, bookIDs: [10])])
        shelves = ShelfEditor(remote: server, store: store)
    }

    func shelf(_ serverID: Int) throws -> ShelfSummary {
        try #require(try store.shelves().first { $0.serverID == serverID })
    }

    @Test func addAndRemoveAreVerifiedAndStored() async throws {
        let detective = try shelf(1)
        #expect(try await shelves.add(bookID: 25, toShelf: detective) == .changed)
        #expect(try store.shelfBookIDs(shelf: 1) == [10, 25])
        #expect(try await shelves.add(bookID: 25, toShelf: detective) == .alreadyInState)
        #expect(try await shelves.remove(bookID: 10, fromShelf: detective) == .changed)
        #expect(try store.shelfBookIDs(shelf: 1) == [25])
    }

    @Test func archivedBooksKeepTheirMembership() async throws {
        server.update(25) { $0.isArchived = true }
        try store.setBookState(id: 25, isArchived: true)
        try await shelves.add(bookID: 25, toShelf: try shelf(1))
        #expect(Set(try store.shelfBookIDs(shelf: 1)) == [10, 25])
        try await shelves.remove(bookID: 10, fromShelf: try shelf(1))
        #expect(try store.shelfBookIDs(shelf: 1) == [25])
    }

    @Test func refusalsPropagate() async throws {
        server.failures["shelfAdd"] = .forbidden
        await #expect(throws: CWAError.forbidden) { try await shelves.add(bookID: 25, toShelf: try shelf(1)) }
        #expect(try store.shelfBookIDs(shelf: 1) == [10])
    }

    @Test func lifecycle() async throws {
        let id = try await shelves.create(name: "  Summer Reading ", isPublic: false, koboSync: nil)
        #expect(try shelf(id).name == "Summer Reading")
        #expect(try shelf(id).bookCount == 0)
        try await shelves.rename(try shelf(id), to: "Autumn Reading")
        #expect(try shelf(id).name == "Autumn Reading")
        #expect(try shelf(1).bookCount == 1, "other shelves keep their membership")
        try await shelves.delete(try shelf(id))
        #expect(try store.shelves().map(\.serverID) == [1])
        await #expect(throws: CWAError.self) { try await shelves.create(name: " ", isPublic: false, koboSync: nil) }
    }

    @Test func aDeleteTheServerRefusedIsReported() async throws {
        server.failures["shelfDelete"] = .forbidden
        await #expect(throws: CWAError.forbidden) { try await shelves.delete(try shelf(1)) }
        #expect(try store.shelves().count == 1)
    }

    @Test func ensureFavoritesShelfCreatesPrivateShelfAndReusesExisting() async throws {
        let created = try await shelves.ensureFavoritesShelf()
        #expect(created.name == FavoritesShelf.defaultName)
        #expect(created.isPublic == false)
        #expect(created.kind == .regular)

        let countBefore = try store.shelves().count
        let reused = try await shelves.ensureFavoritesShelf()
        #expect(reused.serverID == created.serverID)
        #expect(try store.shelves().count == countBefore)
    }

    @Test func ensureFavoritesShelfAdoptsServerShelfBeforeCreating() async throws {
        // Simulate a private "Favourites" shelf created on another device (on server, not yet in local store).
        _ = try await server.createShelf(ShelfSettings(name: "Favourites", isPublic: false, koboSync: nil))
        let countOnServerBefore = try await server.fetchShelves().count
        let adopted = try await shelves.ensureFavoritesShelf()
        #expect(adopted.name == "Favourites")
        #expect(try await server.fetchShelves().count == countOnServerBefore, "did not create a duplicate")
    }
}

@Suite("store write-through")
struct StoreEditingTests {
    @Test func optimisticStateAndRollback() throws {
        let store = try LibraryStore.inMemory()
        let server = FakeEditingServer(books: [FakeEditingServer.gatsby()])
        let row = server.listing(server.book(25))
        try store.upsertBooks([BookInput(row)])
        let previous = try store.setBookState(id: 25, isRead: true)
        #expect(previous == BookState(isRead: false, isArchived: false))
        #expect(try store.bookCount(matching: { var q = BookQuery(); q.filter.read = .read; return q }()) == 1)
        try store.setBookState(id: 25, isRead: previous?.isRead)
        #expect(try store.bookState(id: 25)?.isRead == false)
        // The next listing row is written even though it matches the original fingerprint.
        try store.setBookState(id: 25, isRead: true)
        #expect(try store.upsertBooks([BookInput(row)]).updated == 1)
        #expect(try store.bookState(id: 25)?.isRead == false)
        #expect(try store.setBookState(id: 99, isRead: true) == nil)
    }
}

/// Thread-safe progress recorder.
final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(EditableField, FieldSaveState)] = []

    func record(_ field: EditableField, _ state: FieldSaveState) {
        lock.withLock { entries.append((field, state)) }
    }

    func states(of field: EditableField) -> [FieldSaveState] {
        lock.withLock { entries.filter { $0.0 == field }.map(\.1) }
    }
}
