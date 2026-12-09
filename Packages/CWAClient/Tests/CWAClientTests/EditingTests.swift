import Foundation
import Testing
@testable import CWAClient

/// Snapshots built from the recorded fixtures: a listing row, `/ajax/book` details, edit form.
enum EditingFixtures {
    static func snapshot(row: String, details: String, form: String, bookID: Int) throws -> BookSnapshot {
        let listing = try #require(try ListBooksParser().parse(try Fixtures.interestingRowPage(row)).books.first)
        let path = "bookdata/\(details)"
        let raw = try Fixtures.data(path)
        let wrapped = (try? JSONSerialization.jsonObject(with: raw) as? [String: Any])?["json"] != nil
        let detail = try BookDetailsParser().parse(wrapped ? try Fixtures.wrappedJSON(path) : raw)
        let editForm = try EditFormParser().parse(try Fixtures.text("editform/\(form)"), bookID: bookID)
        return BookSnapshot(listing: listing, details: detail, form: editForm)
    }

    /// The Great Gatsby: rated 3.5 stars (7), which the form shows as "3".
    static func gatsby() throws -> BookSnapshot {
        try snapshot(row: "gatsby", details: "ajax_book_uuid_gatsby.json", form: "admin_book_gatsby.html", bookID: 25)
    }

    /// The Hound of the Baskervilles: has the tag "Holmes, Sherlock".
    static func hound() throws -> BookSnapshot {
        try snapshot(row: "hound", details: "ajax_book_uuid_hound.json", form: "admin_book_hound.html", bookID: 10)
    }
}

@Suite("editing request builders")
struct EditingRequestTests {
    let builder: RequestBuilder

    init() throws {
        builder = RequestBuilder(configuration: try ServerConfiguration(serverURL: "https://host", userAgent: "UA/1"))
    }

    func body(_ request: HTTPRequest) -> String {
        String(decoding: builder.urlRequest(for: request, csrfToken: "tok").httpBody ?? Data(), as: UTF8.self)
    }

    @Test func singleFieldEdit() {
        let request = CWAClient.editFieldRequest(.title, bookID: 25, value: "The Great Gatsby & Co")
        #expect(request.method == .post)
        #expect(request.path == "/ajax/editbooks/title")
        #expect(request.attachesCSRF)
        #expect(body(request) == "pk=25&value=The%20Great%20Gatsby%20%26%20Co")
        let url = builder.urlRequest(for: request, csrfToken: "tok")
        #expect(url.value(forHTTPHeaderField: "X-CSRFToken") == "tok")
        #expect(url.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true)
    }

    @Test func routeNamesAndSortFlags() {
        #expect(CWAClient.editFieldRequest(.titleSort, bookID: 1, value: "x").path == "/ajax/editbooks/sort")
        #expect(CWAClient.editFieldRequest(.authorSort, bookID: 1, value: "x").path == "/ajax/editbooks/author_sort")
        #expect(CWAClient.editFieldRequest(.seriesIndex, bookID: 1, value: "1.5").path == "/ajax/editbooks/series_index")
        #expect(body(CWAClient.editFieldRequest(.authors, bookID: 3, value: "A & B")) == "pk=3&value=A%20%26%20B&checkA=true")
        #expect(body(CWAClient.editFieldRequest(.authors, bookID: 3, value: "A", recomputeSort: false)) == "pk=3&value=A&checkA=false")
        #expect(body(CWAClient.editFieldRequest(.title, bookID: 3, value: "T", recomputeSort: false)) == "pk=3&value=T&checkT=false")
        #expect(body(CWAClient.editFieldRequest(.tags, bookID: 3, value: "a,b")) == "pk=3&value=a%2Cb")
        #expect(body(CWAClient.editCustomColumnRequest(key: "custom_column_2", bookID: 3, value: "4")) == "pk=3&value=4")
        #expect(CWAClient.editCustomColumnRequest(key: "custom_column_2", bookID: 3, value: "4").path == "/ajax/editbooks/custom_column_2")
    }

    @Test func toggles() {
        let read = CWAClient.toggleReadRequest(bookID: 7)
        #expect(read.path == "/ajax/toggleread/7")
        #expect(read.method == .post)
        #expect(read.body == .none)
        #expect(read.attachesCSRF)
        #expect(CWAClient.toggleArchivedRequest(bookID: 7).path == "/ajax/togglearchived/7")
    }

    @Test func fullFormIsMultipartWithTheCoverFile() {
        let submission = EditFormSubmission(bookID: 25, fields: [FormField("title", "T"), FormField("comments", "<p>x</p>")],
                                            cover: CoverImage(data: Data([0xFF, 0xD8, 0xFF])))
        let request = CWAClient.editFormRequest(submission, boundary: "B")
        #expect(request.path == "/admin/book/25")
        #expect(request.expects == .html)
        let text = String(decoding: builder.urlRequest(for: request, csrfToken: "tok").httpBody ?? Data(), as: UTF8.self)
        #expect(text.contains("Content-Disposition: form-data; name=\"title\"\r\n\r\nT\r\n"))
        #expect(text.contains("name=\"comments\"\r\n\r\n<p>x</p>\r\n"))
        #expect(text.contains("name=\"btn-upload-cover\"; filename=\"cover.jpg\"\r\nContent-Type: image/jpeg"))
        #expect(!text.contains("csrf_token"), "the token travels as a header")
        #expect(builder.urlRequest(for: request, csrfToken: "tok").value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
    }

    @Test func shelfRequests() {
        let add = CWAClient.addToShelfRequest(shelfID: 4, bookID: 25)
        #expect(add.path == "/shelf/add/4/25")
        #expect(add.headers["X-Requested-With"] == "XMLHttpRequest")
        #expect(CWAClient.removeFromShelfRequest(shelfID: 4, bookID: 25).path == "/shelf/remove/4/25")
        #expect(CWAClient.deleteShelfRequest(shelfID: 9).path == "/shelf/delete/9")
        let create = CWAClient.shelfFormRequest(path: "/shelf/create", settings: ShelfSettings(name: "To Read & Later", isPublic: true, koboSync: true))
        #expect(body(create) == "title=To%20Read%20%26%20Later&is_public=on&kobo_sync=on")
        let privateShelf = CWAClient.shelfFormRequest(path: "/shelf/edit/3", settings: ShelfSettings(name: "X", isPublic: false, koboSync: nil))
        #expect(body(privateShelf) == "title=X")
    }
}

@Suite("editing response parsing")
struct EditingParserTests {
    @Test func fieldEditAnswers() throws {
        #expect(try FieldEditParser().parse(Data(#"{"success": true, "newValue": "Mystery, Detective"}"#.utf8)) == FieldEditResult(newValue: "Mystery, Detective"))
        #expect(try FieldEditParser().parse(Data(#"{"success": true, "newValue": 1.5}"#.utf8)) == FieldEditResult(newValue: "1.5"))
        #expect(try FieldEditParser().parse(Data()) == FieldEditResult(newValue: nil), "unchanged title: empty body")
        #expect(throws: CWAError.rejected("Invalid languages in request: fr")) {
            try FieldEditParser().parse(Data(#"{"success": false, "msg": "Invalid languages in request: fr"}"#.utf8))
        }
        #expect(throws: CWAError.self) { try FieldEditParser().parse(Data("<html>".utf8)) }
    }

    @Test func plainTextRefusalsAreNotCSRFFailures() throws {
        let config = try ServerConfiguration(serverURL: "http://cwa.test")
        let request = CWAClient.addToShelfRequest(shelfID: 1, bookID: 2)
        let already = HTTPResponse(statusCode: 400, headers: ["Content-Type": "text/html; charset=utf-8"],
                                   body: Data("Book is already part of the shelf: Detective Fiction".utf8), url: URL(string: "http://cwa.test/")!)
        #expect(ResponseClassifier.classify(already, for: request, configuration: config) == .failure(.rejected("Book is already part of the shelf: Detective Fiction")))
        let forbidden = HTTPResponse(statusCode: 403, body: Data("Sorry you are not allowed to add a book to the that shelf".utf8), url: URL(string: "http://cwa.test/")!)
        #expect(ResponseClassifier.classify(forbidden, for: request, configuration: config) == .failure(.forbidden))
        let csrfPage = try Fixtures.text("auth/login_post_no_csrf.html")
        #expect(ResponseClassifier.classify(.html(csrfPage, status: 400), for: request, configuration: config) == .csrfRejected)
    }

    @Test func shelfFormFixtures() throws {
        let create = try ShelfFormParser().parse(try Fixtures.text("shelves/shelf_create_editor.html"))
        #expect(create.name == "")
        #expect(create.offersPublic, "the editor has the edit-shelves role")
        #expect(create.koboSync == nil, "Kobo sync is off on the test server")
        let edit = try ShelfFormParser().parse(try Fixtures.text("shelves/shelf_edit_editor.html"))
        #expect(edit.name == "Editor Picks")
        #expect(!edit.isPublic)
        #expect(throws: CWAError.self) { try ShelfFormParser().parse("<html><body>no form</body></html>") }
    }

    @Test func locationsResolveBelowAPrefix() throws {
        let config = try ServerConfiguration(serverURL: "https://host/calibre")
        #expect(CWAClient.routePath(ofLocation: "/calibre/shelf/12", configuration: config) == "/shelf/12")
        #expect(CWAClient.routePath(ofLocation: "https://host/calibre/book/3?x=1", configuration: config) == "/book/3")
        #expect(CWAClient.routePath(ofLocation: "/calibre/", configuration: config) == "/")
    }
}

@Suite("metadata values")
struct MetadataValueTests {
    @Test func publicationDates() {
        #expect(PublicationDate(formValue: "1925-04-10") == PublicationDate(year: 1925, month: 4, day: 10))
        #expect(PublicationDate(formValue: "0101-01-01") == nil, "calibre's undefined date")
        #expect(PublicationDate(formValue: "") == nil)
        #expect(PublicationDate(formValue: "1925-13-10") == nil)
        #expect(PublicationDate(year: 812, month: 1, day: 2).formValue == "0812-01-02")
        let parsed = CWADateParser.parsePublicationDate("1813-01-28 00:00:00")
        #expect(parsed.map(PublicationDate.init(date:)) == PublicationDate(year: 1813, month: 1, day: 28))
    }

    @Test func ratingAndIndexText() {
        #expect(RatingValue.stars(7) == "3.5")
        #expect(RatingValue.stars(8) == "4")
        #expect(RatingValue.stars(nil) == "")
        #expect(RatingValue.stars(0) == "")
        #expect(SeriesIndexValue.text(5) == "5")
        #expect(SeriesIndexValue.text(1.5) == "1.5")
        #expect(SeriesIndexValue.text(2.25) == "2.25")
    }

    @Test func snapshotCombinesTheSources() throws {
        let gatsby = try EditingFixtures.gatsby().metadata
        #expect(gatsby.rating == 7)
        #expect(gatsby.pubdate == PublicationDate(year: 1925, month: 4, day: 10))
        #expect(gatsby.identifiers.contains(BookIdentifier(type: "isbn", value: "9780743273565")))
        #expect(gatsby.series == nil && gatsby.seriesIndex == nil)
        let hound = try EditingFixtures.hound().metadata
        #expect(hound.tags.contains("Holmes, Sherlock"), "exact tags from the details, not the comma-split listing")
        #expect(hound.publisher == "George Newnes")
    }
}

@Suite("server value rules")
struct ServerValueRuleTests {
    @Test func likePatterns() {
        #expect(ServerValueRules.likeMatches(pattern: "mystery", value: "Mystery"))
        #expect(ServerValueRules.likeMatches(pattern: "a_c", value: "abc"))
        #expect(!ServerValueRules.likeMatches(pattern: "a_c", value: "ac"))
        #expect(ServerValueRules.likeMatches(pattern: "100%", value: "100 percent"))
        #expect(ServerValueRules.likeMatches(pattern: "%", value: ""))
        #expect(!ServerValueRules.likeMatches(pattern: "Mystery", value: "Mysteries"))
    }

    @Test func renameVictims() {
        let tags = ["Mystery", "Sci_Fi", "SciXFi", "Classics"]
        #expect(ServerValueRules.renameVictims(of: "mystery", among: tags) == ["Mystery"])
        #expect(ServerValueRules.renameVictims(of: "Mystery", among: tags) == [], "the exact name is not a victim")
        #expect(ServerValueRules.renameVictims(of: "Sci_Fi", among: tags) == ["SciXFi"], "underscore is a wildcard")
        #expect(ServerValueRules.renameVictims(of: "Horror", among: tags) == [])
    }

    @Test func descriptionHazards() {
        #expect(ServerValueRules.descriptionHazards("<p>Plain <b>bold</b> <i>it</i> <a href=\"https://x.org\">l</a></p>").isEmpty)
        #expect(ServerValueRules.descriptionHazards(nil).isEmpty)
        #expect(ServerValueRules.descriptionHazards("Just text").isEmpty)
        let hazards = ServerValueRules.descriptionHazards("<div class=\"x\"><u>under</u><hr/></div>")
        #expect(hazards.count == 2)
        #expect(hazards[0].contains("<hr>") && hazards[0].contains("<u>"))
        #expect(hazards[1].contains("class on <div>"))
        #expect(!ServerValueRules.descriptionHazards("<p>x &lt;b&gt;y&lt;/b&gt;</p>").isEmpty, "escaped markup would be unescaped by the form")
        #expect(ServerValueRules.descriptionHazards("<p>Tom &amp; Jerry, 1 &lt; 2</p>").isEmpty)
        #expect(!ServerValueRules.descriptionHazards("<a href=\"javascript:x\">l</a>").isEmpty)
    }

    @Test func descriptionNormalisation() {
        #expect(ServerValueRules.normalisedDescription("<p>a</p>\n<p>b<br/>c</p> ") == ServerValueRules.normalisedDescription("<p>a</p><p>b<br>c</p>"))
        #expect(ServerValueRules.normalisedDescription(nil) == ServerValueRules.normalisedDescription(""))
    }
}

@Suite("full-form protector")
struct FullFormProtectorTests {
    @Test func refusesABookWithACommaTag() throws {
        let hound = try EditingFixtures.hound()
        let form = try #require(hound.form)
        let result = FullFormProtector.plan(form: form, current: hound.metadata, change: FullFormChange(pubdate: .some(PublicationDate(year: 1902, month: 4, day: 2))))
        guard case .failure(let refusal) = result else {
            Issue.record("expected a refusal")
            return
        }
        #expect(refusal.reason == .commaTags(["Holmes, Sherlock"]))
        #expect(refusal.localizedDescription.contains("Holmes, Sherlock"))
    }

    @Test func noOpPlanSendsEveryFieldBackWithTheTrueHalfStarRating() throws {
        let gatsby = try EditingFixtures.gatsby()
        let form = try #require(gatsby.form)
        let plan = try FullFormProtector.plan(form: form, current: gatsby.metadata, change: FullFormChange()).get()
        let sent = plan.submission.fields
        #expect(plan.submission.value(of: "rating") == "3.5", "the form showed \(form.value(of: "rating") ?? "")")
        #expect(form.value(of: "rating") == "3", "the template truncates")
        #expect(!sent.contains { $0.name == "csrf_token" || $0.name == "detail_view" })
        // Every other field is exactly as the server presented it, in the same order.
        let expectedFields = form.fields.filter { !["csrf_token", "detail_view"].contains($0.name) }
            .map { $0.name == "rating" ? FormField("rating", "3.5") : $0 }
        #expect(sent == expectedFields)
        #expect(plan.submission.value(of: "pubdate") == "1925-04-10")
        #expect(plan.submission.value(of: "comments")?.hasPrefix("<p>Long Island") == true, "the description is raw HTML, decoded from the textarea")
        #expect(plan.expected == gatsby.metadata)
        #expect(plan.submission.cover == nil)
    }

    @Test func changesOnlyThePublicationDate() throws {
        let gatsby = try EditingFixtures.gatsby()
        let form = try #require(gatsby.form)
        let newDate = PublicationDate(year: 1925, month: 4, day: 11)
        let plan = try FullFormProtector.plan(form: form, current: gatsby.metadata, change: FullFormChange(pubdate: .some(newDate))).get()
        #expect(plan.submission.value(of: "pubdate") == "1925-04-11")
        var expected = gatsby.metadata
        expected.pubdate = newDate
        #expect(plan.expected == expected)
        let cleared = try FullFormProtector.plan(form: form, current: gatsby.metadata, change: FullFormChange(pubdate: .some(nil))).get()
        #expect(cleared.submission.value(of: "pubdate") == "")
        #expect(cleared.expected.pubdate == nil)
    }

    @Test func replacesTheIdentifierRowsAsAWhole() throws {
        let gatsby = try EditingFixtures.gatsby()
        let form = try #require(gatsby.form)
        let identifiers = [BookIdentifier(type: "isbn", value: "9780743273565"), BookIdentifier(type: "goodreads", value: "4671")]
        let plan = try FullFormProtector.plan(form: form, current: gatsby.metadata, change: FullFormChange(identifiers: identifiers)).get()
        let rows = plan.submission.fields.filter { $0.name.hasPrefix("identifier-") }
        #expect(rows == [FormField("identifier-type-new0", "isbn"), FormField("identifier-val-new0", "9780743273565"),
                         FormField("identifier-type-new1", "goodreads"), FormField("identifier-val-new1", "4671")])
        #expect(plan.expected.identifiers == identifiers)
        // Untouched when not changing identifiers.
        let keep = try FullFormProtector.plan(form: form, current: gatsby.metadata, change: FullFormChange()).get()
        #expect(keep.submission.fields.filter { $0.name.hasPrefix("identifier-") } == form.fields.filter { $0.name.hasPrefix("identifier-") })
    }

    @Test func coverChangesCarryTheFileOrURL() throws {
        let gatsby = try EditingFixtures.gatsby()
        let form = try #require(gatsby.form)
        let image = CoverImage(data: Data([1, 2, 3]))
        let file = try FullFormProtector.plan(form: form, current: gatsby.metadata, change: FullFormChange(coverImage: image)).get()
        #expect(file.submission.cover == image)
        #expect(file.submission.value(of: "cover_url") == "")
        let url = try FullFormProtector.plan(form: form, current: gatsby.metadata, change: FullFormChange(coverURL: "https://example.org/c.jpg")).get()
        #expect(url.submission.value(of: "cover_url") == "https://example.org/c.jpg")
    }

    @Test func refusesUnsafeOrUnrecognisedForms() throws {
        let gatsby = try EditingFixtures.gatsby()
        var form = try #require(gatsby.form)
        var risky = gatsby.metadata
        risky.comments = "<p>A <u>styled</u> description</p>"
        guard case .failure(let hazard) = FullFormProtector.plan(form: form, current: risky, change: FullFormChange()) else {
            Issue.record("expected a description refusal"); return
        }
        if case .descriptionHazards = hazard.reason {} else { Issue.record("wrong reason \(hazard.reason)") }

        guard case .failure(let rename) = FullFormProtector.plan(form: form, current: gatsby.metadata, change: FullFormChange(),
                                                                 knownAuthors: ["f. scott fitzgerald", "F. Scott Fitzgerald"]) else {
            Issue.record("expected an author-rename refusal"); return
        }
        #expect(rename.reason == .authorRename(author: "F. Scott Fitzgerald", victims: ["f. scott fitzgerald"]))

        var stale = gatsby.metadata
        stale.title = "Something Else"
        guard case .failure(let mismatch) = FullFormProtector.plan(form: form, current: stale, change: FullFormChange()) else {
            Issue.record("expected a mismatch refusal"); return
        }
        if case .formMismatch(let field, _, _) = mismatch.reason { #expect(field == "the title") } else { Issue.record("wrong reason") }

        var unrated = gatsby.metadata
        unrated.rating = nil
        guard case .failure(let rating) = FullFormProtector.plan(form: form, current: unrated, change: FullFormChange()) else {
            Issue.record("an unknown rating must never be sent back as empty"); return
        }
        if case .formMismatch(let field, _, _) = rating.reason { #expect(field == "the rating") } else { Issue.record("wrong reason") }

        form.fields.removeAll { $0.name == "pubdate" }
        #expect(FullFormProtector.plan(form: form, current: gatsby.metadata, change: FullFormChange()) == .failure(FullFormRefusal(.missingField("pubdate"))))
    }

    @Test func reconcileRepairsWhatTheFormMangled() throws {
        let expected = try EditingFixtures.gatsby().metadata
        var observed = expected
        observed.rating = 6 // half star truncated
        observed.authorSort = "Fitzgerald, F." // recomputed
        observed.tags = ["Jazz Age", "Classics", "American Literature"] // order only: not a difference
        let (repairs, unrepairable) = FullFormProtector.reconcile(expected: expected, observed: observed)
        #expect(unrepairable.isEmpty)
        #expect(repairs == [FieldRepair(.field(.authorSort), value: "Fitzgerald, F. Scott"), FieldRepair(.field(.rating), value: "3.5")])
    }

    @Test func reconcileReportsWhatCannotBeRepaired() throws {
        var expected = try EditingFixtures.hound().metadata
        expected.pubdate = PublicationDate(year: 1902, month: 4, day: 2)
        var observed = expected
        observed.tags = observed.tags.flatMap { $0 == "Holmes, Sherlock" ? ["Holmes", "Sherlock"] : [$0] }
        observed.pubdate = nil
        observed.title = "Hound"
        let (repairs, unrepairable) = FullFormProtector.reconcile(expected: expected, observed: observed)
        #expect(repairs == [FieldRepair(.field(.title), value: "The Hound of the Baskervilles", recomputeSort: false)])
        #expect(Set(unrepairable.map(\.field)) == ["tags", "publication date"])
    }

    @Test func comparisonEquivalences() throws {
        let base = try EditingFixtures.gatsby().metadata
        var other = base
        other.languages = base.languages.map { $0.uppercased() }
        other.comments = (base.comments ?? "") + "\n"
        #expect(MetadataComparison.differences(expected: base, observed: other).isEmpty)
        other.seriesIndex = 4 // no series: index ignored
        #expect(MetadataComparison.differences(expected: base, observed: other).isEmpty)
        other.identifiers = [BookIdentifier(type: "ISBN", value: "1")]
        #expect(MetadataComparison.differences(expected: base, observed: other).map(\.field) == [.identifiers])
        #expect(MetadataComparison.differences(expected: base, observed: other, compareIdentifiers: false).isEmpty)
    }
}
