import Foundation
import Testing
@testable import CWAClient

/// The library shapes (release plan 1.5, docs/COMPATIBILITY.md "Library shapes"): answers
/// recorded from a disposable CWA 4.0.8 server seeded by `test-server/shapes.py`
/// (`test-server/record_shapes_fixtures.py`). Books are found by uuid: ids differ per server.
@Suite("library shapes (recorded answers)")
struct LibraryShapesTests {
    static func listing() throws -> [String: RemoteBook] {
        let page = try ListBooksParser().parse(try Fixtures.data("shapes/listbooks.json"))
        return Dictionary(uniqueKeysWithValues: page.books.map { ($0.uuid, $0) })
    }

    static func opds() throws -> [String: OPDSBookEntry] {
        let feed = try OPDSParser().parse(try Fixtures.data("shapes/opds_new.xml"))
        return Dictionary(feed.entries.compactMap(OPDSBookEntry.init(entry:)).map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
    }

    static func details(_ key: String) throws -> RemoteBookDetails {
        let all = try #require(JSONSerialization.jsonObject(with: Fixtures.data("shapes/ajax_book.json")) as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: try #require(all[key]))
        return try #require(try BookDetailsParser().parse(data))
    }

    func book(_ key: String, in books: [String: RemoteBook]) throws -> RemoteBook {
        try #require(books["colophon-shape-\(key)"], "no \(key) in the recording")
    }

    // MARK: Comma tags, punctuation

    @Test func commaTagsStayWholeInEverySource() throws {
        let listed = try book("comma-000", in: Self.listing())
        #expect(listed.tags == ["Fiction, Historical", "History, Modern"], "the listing joins with \",\"; \", \" is glued back")
        let feed = try Self.opds()
        let entries = feed.filter { $0.key.hasPrefix("colophon-shape-comma-") }
        #expect(entries.count == 35, "the newest 60 books: 25 other shapes, then comma books")
        let commaTags = Set(entries.values.flatMap(\.tags)).filter { $0.contains(",") }
        #expect(commaTags.isSubset(of: ["Fiction, Historical", "Science fiction, Hard", "History, Modern",
                                        "Art, Design, Architecture", "Cookery, French"]))
        #expect(commaTags.count == 5)
        #expect(try Self.details("comma-000").tags == ["Fiction, Historical", "History, Modern"])
    }

    @Test func punctuationInAuthorsAndSeries() throws {
        let books = try Self.listing()
        let rain = try book("punct-0", in: books)
        #expect(rain.authors == ["O'Brien, Flann"], "a comma inside a name arrives as \"|\"")
        #expect(rain.series == "The Wheel / Time: Part (One)")
        #expect(rain.seriesIndex == 1.5)
        #expect(rain.title == "...And Then the Rain")
        let quien = try book("punct-1", in: books)
        #expect(quien.series == "Ännchen's \"Quoted\" Series")
        #expect(quien.seriesIndex == 0)
        #expect(quien.authors == ["Saint-Exupéry, Antoine de"])
        let salem = try book("punct-2", in: books)
        #expect(salem.authors == ["J. R. R. Tolkien", "bell hooks"])
        #expect(salem.series == "#1 Ladies' Series" && salem.seriesIndex == 100)
        #expect(try book("punct-3", in: books).authors == ["Ngũgĩ wa Thiong'o"])
        #expect(try book("punct-4", in: books).authors == ["Prince"])
        #expect(try Self.details("punct-0").authors == ["O'Brien, Flann"])
        #expect(try Self.opds()["colophon-shape-punct-0"]?.authors == ["O'Brien, Flann"])
    }

    // MARK: Non-Latin text

    @Test func nonLatinTitlesArriveUnchanged() throws {
        let books = try Self.listing()
        #expect(try book("script-ja", in: books).title == "吾輩は猫である")
        #expect(try book("script-ja", in: books).authors == ["夏目漱石"])
        #expect(try book("script-ar", in: books).title == "ألف ليلة وليلة")
        #expect(try book("script-he", in: books).authors == ["ש״י עגנון"])
        #expect(try book("script-ru", in: books).authorSort == "Толстой, Лев")
        // CWA keeps a decomposed title decomposed; the store's search and sort treat both forms alike.
        let nfd = try book("script-nfd", in: books)
        // (Swift's == treats the two forms as equal, so compare the scalars.)
        #expect(Array(nfd.title.unicodeScalars) == Array("Café Zoë Decomposed".decomposedStringWithCanonicalMapping.unicodeScalars))
        #expect(try book("script-nfc", in: books).title == "Café Zoë")
    }

    @Test func downloadNamesKeepNonLatinText() throws {
        let headers = try #require(JSONSerialization.jsonObject(with: Fixtures.data("shapes/download_headers.json")) as? [String: [String: Any]])
        func name(_ key: String) throws -> String? {
            ContentDisposition.filename(try #require(headers[key]?["content-disposition"] as? String))
        }
        #expect(try name("script-ja") == "吾輩は猫である - 夏目漱石.epub")
        #expect(try name("script-ar") == "ألف ليلة وليلة - نجيب محفوظ.epub")
        #expect(try name("comic-cbz") == "Shape Comic CBZ - Shape Artist.cbz")
        #expect(try name("comic-cbr") == "Shape Comic CBR - Shape Artist.cbr")
        // The stored author form ("|" for the comma) is what CWA puts in the file name.
        #expect(try name("punct-0") == "...And Then the Rain - O'Brien| Flann.epub")
        // CWA cuts the 600-character title in the file name itself.
        let long = try #require(try name("long-title"))
        #expect(long.hasSuffix(".epub") && long.utf8.count < 200)
        #expect(headers["comic-cbr"]?["content-type"] as? String == "application/vnd.comicbook-rar")
    }

    // MARK: Formats, odd books

    @Test func comicsPDFsAndManyFormats() throws {
        #expect(try Self.details("comic-cbz").formats.map(\.format) == ["CBZ"])
        #expect(try Self.details("comic-cbr").formats.map(\.format) == ["CBR"])
        #expect(try Self.details("pdf-only").formats.map(\.format) == ["PDF"])
        let many = try Self.details("many-formats").formats.map(\.format)
        #expect(Set(many) == ["EPUB", "PDF", "TXT", "HTML", "RTF", "FB2", "DOCX", "CBZ", "MOBI", "AZW3"])
        let feed = try Self.opds()
        #expect(Set(try #require(feed["colophon-shape-many-formats"]).formats.map(\.format)).count == 10)
        #expect(try #require(feed["colophon-shape-comic-cbz"]).formats.map(\.format) == ["CBZ"])
        let books = try Self.listing()
        #expect(try book("comic-cbz", in: books).hasCover)
        #expect(!(try book("no-cover", in: books).hasCover))
    }

    @Test func oddBooks() throws {
        let books = try Self.listing()
        #expect(try book("no-author", in: books).authors == ["Unknown"], "calibre files a book without authors under Unknown")
        let long = try book("long-title", in: books)
        #expect(long.title.count == 593, "shapes.py's LONG_TITLE, whole")
        let huge = try book("huge-description", in: books)
        #expect((huge.comments?.utf8.count ?? 0) > 290_000)
    }

    // MARK: Custom columns

    /// CWA leaves series-like and composite columns out of every page and route (`cc_exceptions`
    /// in its db.py): the listing, OPDS and the edit form never mention `#shelfseries` or `#summary`,
    /// so a full-form save cannot touch them.
    @Test func seriesAndCompositeColumnsAreInvisible() throws {
        let books = try Self.listing()
        let custom = try book("custom", in: books)
        #expect(!custom.customColumns.contains { $0.value.contains("Side Stories") || $0.value.contains(" by ") })
        #expect(custom.customColumns.allSatisfy { (Int($0.key.dropFirst("custom_column_".count)) ?? 99) <= 9 }, "only the nine seeded columns")
        let html = try Fixtures.text("shapes/editform_custom.html")
        let form = try EditFormParser().parse(html, bookID: custom.id)
        #expect(form.customColumns.count == 9)
        #expect(!form.customColumns.contains { $0.label.contains("Shelf Series") || $0.label.contains("Summary") })
        #expect(!html.contains("Side Stories"))
    }

    // MARK: Restricted account, anonymous browsing

    @Test func restrictedAccountSeesFewerBooksAndCannotDownload() throws {
        let summary = try #require(JSONSerialization.jsonObject(with: Fixtures.data("shapes/restricted.json")) as? [String: Any])
        #expect(summary["listbooksTotal"] as? Int == (summary["editorTotal"] as? Int).map { $0 - 2 }, "the two books with the denied tag are hidden")
        #expect((summary["hiddenBooksListed"] as? [String])?.isEmpty == true)
        #expect(summary["downloadStatus"] as? Int == 403)
        // CWA 4.0.8 does not apply denied tags to /ajax/book: the hidden book's details are served.
        // Colophon asks only for books the listing showed, so it never shows them.
        #expect(summary["hiddenBookDetailsStatus"] as? Int == 200)
        let page = try HTMLPageParser().parse(try Fixtures.text("shapes/restricted_me.html"))
        let roles = page.layoutRoles
        #expect(roles.isLayoutPage)
        #expect(!roles.isAdmin && !roles.canUpload)
        #expect(roles.canEdit == false)
        #expect(page.accountName == "restricted")
        // The sidebar's "Downloaded Books" (/download/stored/) is on every page; only links to a
        // book's files mean the download role.
        let book = try Fixtures.text("shapes/restricted_book.html")
        #expect(book.contains("/download/stored/"))
        #expect(try HTMLPageParser().parse(book).bookPageRoles == BookPageRoles(canDelete: false, canDownload: false))
    }

    @Test func anonymousBrowsingStillSendsLostSessionsToSignIn() throws {
        let table = try #require(JSONSerialization.jsonObject(with: Fixtures.data("shapes/anon_on_status.json")) as? [String: [String: Int]])
        // The sync's first read and the account check still redirect a missing or stale session.
        #expect(table["/ajax/listbooks?limit=1"] == ["none": 302, "staleCookie": 302, "wrongBasic": 302])
        #expect(table["/me"]?["staleCookie"] == 302)
        // The Basic routes answer anyone as Guest, but a wrong password is still refused, and the
        // client never sends a Basic route without a password (CWASession: noCredentials).
        #expect(table["/opds/new"] == ["none": 200, "staleCookie": 200, "wrongBasic": 401])
        #expect(table["/ajax/book/colophon-shape-pdf-only"]?["wrongBasic"] == 401)
        // HTML pages show the Guest's library: never read as the account's (see htmlShelfBooks).
        #expect(table["/"]?["staleCookie"] == 200)
        let login = try #require(LoginPageInfo.parse(try Fixtures.text("shapes/login_anon_on.html")))
        #expect(login.hasPasswordForm, "the sign-in form is still offered")
    }
}
