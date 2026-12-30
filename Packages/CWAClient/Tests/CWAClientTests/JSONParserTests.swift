import Foundation
import Testing
@testable import CWAClient

@Suite("listbooks parser")
struct ListBooksParserTests {
    let page: BookListPage

    init() throws {
        page = try ListBooksParser().parse(try Fixtures.data("listbooks/all_rows.json"))
    }

    func book(_ id: Int) throws -> RemoteBook {
        try #require(page.books.first { $0.id == id })
    }

    @Test func pageTotals() {
        #expect(page.total == 34)
        #expect(page.totalNotFiltered == 34)
        #expect(page.books.count == 34)
    }

    @Test func basicFields() throws {
        let pride = try book(2)
        #expect(pride.uuid == "126d40a1-acac-4e85-b6b5-5e046f89c9a4")
        #expect(pride.title == "Pride and Prejudice")
        #expect(pride.authors == ["Jane Austen"])
        #expect(pride.authorSort == "Austen, Jane")
        #expect(pride.languages == ["English"])
        #expect(pride.publishers == ["T. Egerton, Whitehall"], "a comma inside a publisher name survives")
        #expect(pride.isRead)
        #expect(!pride.isArchived)
        #expect(pride.hasCover)
        #expect(pride.fileCount == 2, "EPUB + TXT")
        #expect(pride.isbn == "9780141439518")
        #expect(pride.dateAdded == CWADateParser.parse("2026-12-09T01:51:12+00:00"))
    }

    @Test func multiAuthorStrings() throws {
        #expect(try book(12).authors == ["Alexander Hamilton", "John Jay", "James Madison"])
        #expect(try book(13).authors == ["Mark Twain", "Charles Dudley Warner"])
    }

    @Test func commaContainingTag() throws {
        let hound = try book(10)
        #expect(hound.tags == ["Classics", "Detective", "Holmes, Sherlock", "Holmes; Sherlock (Fictitious character)", "Mystery"])
    }

    @Test func seriesAndIndex() throws {
        let hound = try book(10)
        #expect(hound.series == "Sherlock Holmes")
        #expect(hound.seriesIndex == 5)
        let worlds = try book(32)
        #expect(worlds.series == "Wells Scientific Romances")
        #expect(worlds.seriesIndex == 1.5)
        let emma = try book(3)
        #expect(emma.series == nil)
        #expect(emma.seriesIndex == nil, "listbooks reports 1.0 for books without a series")
    }

    @Test func missingFieldsBecomeNil() throws {
        let gettysburg = try book(34)
        #expect(gettysburg.comments == nil)
        #expect(gettysburg.tags.isEmpty)
        #expect(gettysburg.publishers.isEmpty)
        #expect(gettysburg.isbn == nil)
        #expect(gettysburg.customColumns.isEmpty)
        let modest = try book(26)
        #expect(!modest.hasCover)
    }

    @Test func multipleLanguagesAndArchived() throws {
        #expect(try book(23).languages == ["English", "French"])
        #expect(try book(20).isArchived)
    }

    @Test func customColumnsWithLabels() throws {
        let pride = try book(2)
        #expect(pride.customColumns == [
            CustomColumnValue(key: "custom_column_1", label: "Mood", value: "Happy"),
            CustomColumnValue(key: "custom_column_2", label: "Times Read", value: "5"),
            CustomColumnValue(key: "custom_column_3", label: "Genre", value: "Romance"),
        ])
    }

    @Test func multiValueColumnsRepeatTheirLabel() throws {
        let body = Data(#"""
            {"total": 1, "totalNotFiltered": 1, "rows": [{"id": 18, "uuid": "u", "title": "Frankenstein",
             "atom_timestamp": "2026-12-09T01:51:12+00:00", "custom_column_1": "", "custom_column_3": "Horror,Science Fiction",
             "custom_column_9": "Gutenberg mirror",
             "custom_extra_fill": [{"name": "Genre", "value": "Horror"}, {"name": "Genre", "value": "Science Fiction"},
                                   {"name": "Source", "value": "Gutenberg mirror"}]}]}
            """#.utf8)
        let book = try #require(try ListBooksParser().parse(body).books.first)
        #expect(book.customColumns == [
            CustomColumnValue(key: "custom_column_3", label: "Genre", value: "Horror,Science Fiction"),
            CustomColumnValue(key: "custom_column_9", label: "Source", value: "Gutenberg mirror"),
        ])
    }

    @Test func interestingRows() throws {
        let dracula = try #require(try ListBooksParser().parse(try Fixtures.interestingRowPage("dracula")).books.first)
        #expect(dracula.title == "Dracula")
        #expect(!dracula.customColumns.isEmpty)
    }

    @Test func rowWithoutIDIsADecodingError() {
        let body = Data(#"{"total": 1, "totalNotFiltered": 1, "rows": [{"uuid": "x", "atom_timestamp": "2026-12-09T01:51:12+00:00"}]}"#.utf8)
        #expect(throws: CWAError.decoding("listbooks row without id")) {
            try ListBooksParser().parse(body)
        }
    }

    @Test func missingRowsIsUnsupported() {
        #expect(throws: CWAError.unsupportedServer("listbooks response has no rows array")) {
            try ListBooksParser().parse(Data(#"{"error": "nope"}"#.utf8))
        }
    }

    @Test func htmlIsADecodingError() throws {
        #expect(throws: CWAError.self) {
            try ListBooksParser().parse(try Fixtures.data("auth/login_get.html"))
        }
    }

    @Test func lenientTypes() throws {
        let body = Data(#"""
        {"total": "1", "rows": [{"id": "7", "uuid": "u", "title": "T", "atom_timestamp": "2026-12-09T01:51:12Z",
          "has_cover": true, "series": "S", "series_index": "2.5", "is_archived": 0, "read_status": "true"}]}
        """#.utf8)
        let book = try #require(try ListBooksParser().parse(body).books.first)
        #expect(book.id == 7)
        #expect(book.titleSort == "T")
        #expect(book.hasCover)
        #expect(book.seriesIndex == 2.5)
        #expect(!book.isArchived)
        #expect(book.isRead)
    }
}

@Suite("ajax/book parser")
struct BookDetailsParserTests {
    @Test func prideHasRatingFormatsAndPubdate() throws {
        let details = try #require(try BookDetailsParser().parse(try Fixtures.wrappedJSON("bookdata/ajax_book_uuid.json")))
        #expect(details.id == 2)
        #expect(details.uuid == "126d40a1-acac-4e85-b6b5-5e046f89c9a4")
        #expect(details.rating == 10, "string \"10.0\" on the 0–10 scale")
        #expect(details.pubdate == CWADateParser.parse("1813-01-28T00:00:00Z"))
        #expect(details.formats.map(\.format) == ["EPUB", "TXT"])
        #expect(details.formats.first?.size == 608_641)
        #expect(details.languageCodes == ["eng"])
        #expect(details.lastModified == CWADateParser.parse("2026-12-09 01:58:24.195561"))
    }

    @Test func unratedIsNil() throws {
        let details = try #require(try BookDetailsParser().parse(try Fixtures.wrappedJSON("bookdata/ajax_book_uuid_frankenstein.json")))
        #expect(details.rating == nil, "float 0.0 means unrated")
        #expect(details.formats.map(\.format) == ["EPUB", "PDF"])
    }

    @Test func otherRecordedBooks() throws {
        let hound = try #require(try BookDetailsParser().parse(try Fixtures.wrappedJSON("bookdata/ajax_book_uuid_hound.json")))
        #expect(hound.tags.contains("Holmes, Sherlock"), "exact tag list keeps the comma tag")
        let gettysburg = try #require(try BookDetailsParser().parse(try Fixtures.wrappedJSON("bookdata/ajax_book_uuid_gettysburg.json")))
        #expect(gettysburg.formats.map(\.format) == ["PDF"])
    }

    @Test func emptyBodyMeansUnknownUUID() throws {
        #expect(try BookDetailsParser().parse(Data()) == nil)
        #expect(try BookDetailsParser().parse(Data("  \n".utf8)) == nil)
    }

    @Test func undefinedPubdateIsNil() throws {
        let body = Data(#"{"application_id": 1, "uuid": "u", "pubdate": "0101-01-01 00:00:00", "rating": 7, "formats": []}"#.utf8)
        let details = try #require(try BookDetailsParser().parse(body))
        #expect(details.pubdate == nil)
        #expect(details.rating == 7)
    }
}

@Suite("health parser and versions")
struct HealthTests {
    @Test func parsesVersion() throws {
        let raw = try HealthParser().parse(Data(#"{"status": "ok", "uptime": 206.47, "version": "CWA/v4.0.8"}"#.utf8))
        #expect(raw == "CWA/v4.0.8")
        let version = try #require(ServerVersion(raw))
        #expect(version == .tested)
        #expect(version.compatibility == .tested)
    }

    @Test func compatibility() throws {
        // The version matrix (docs/COMPATIBILITY.md): the contract suite passes on 4.0.6, 4.0.7, 4.0.8 and 5.0.0.
        #expect(ServerVersion.testedVersions(of: .cwa).map(\.description) == ["4.0.6", "4.0.7", "4.0.8", "5.0.0"])
        #expect(ServerVersion.tested.description == "4.0.8", "the newest tested version")
        #expect(ServerVersion.testedVersionsText(of: .cwa) == "4.0.6, 4.0.7, 4.0.8 and 5.0.0")
        #expect(try #require(ServerVersion("CWA/v4.0.7")).compatibility == .tested)
        #expect(try #require(ServerVersion("CWA/v4.0.6")).compatibility == .tested)
        #expect(try #require(ServerVersion("CWA/v4.0.5")).compatibility == .untested)
        #expect(try #require(ServerVersion("CWA/v4.0.0")).compatibility == .untested)
        #expect(try #require(ServerVersion("CWA/v4.1.0")).compatibility == .untested)
        #expect(try #require(ServerVersion("CWA/v3.1.4")).compatibility == .unsupported)
        #expect(try #require(ServerVersion("v6.0")).compatibility == .unsupported)
        #expect(ServerVersion("nginx/1.25") == nil)
        #expect(try #require(ServerVersion("CWA/v4.0.10")) > .tested)
    }

    /// NextGen names itself in /health; its numbers are its own and never read as CWA's.
    @Test func nextGenVersionsAreKeptApartFromCWAs() throws {
        let nextGen = try #require(ServerVersion("Calibre-Web-NextGen/v4.1.121"))
        #expect(nextGen.product == .nextGen)
        #expect(nextGen.displayName == "NextGen 4.1.121")
        #expect(ServerVersion(nextGen.storageKey) == nextGen, "stored grants parse back")
        #expect(ServerVersion("CWA/v4.1.121") != nextGen)
        #expect(try #require(ServerVersion("Calibre-Web-NextGen/v4.0.8")).compatibility == .untested, "CWA 4.0.8 is tested, not NextGen's")
        #expect(try #require(ServerVersion("Calibre-Web-NextGen/v5.0.0")).compatibility == .unsupported)
        #expect(ServerVersion("CWA/v4.0.8")?.storageKey == "4.0.8", "as stored before NextGen was known")
        #expect(!KoboToken.tokenPageIsReadOnly(on: try #require(ServerVersion("Calibre-Web-NextGen/v4.0.8"))))
        #expect(KoboToken.tokenPageIsReadOnly(on: nextGen))
    }

    @Test func nonCWAHealthIsUnsupported() {
        #expect(throws: CWAError.self) { try HealthParser().parse(Data("<html></html>".utf8)) }
        #expect(throws: CWAError.self) { try HealthParser().parse(Data(#"{"status": "ok"}"#.utf8)) }
    }
}

@Suite("dates and list splitting")
struct DateAndSplittingTests {
    @Test func dateFormats() throws {
        let iso = try #require(CWADateParser.parse("2026-12-09T01:51:12+00:00"))
        #expect(iso.timeIntervalSince1970 == 1_796_781_072)
        #expect(CWADateParser.parse("2026-12-09 01:51:12+00:00") == iso)
        #expect(CWADateParser.parse("2026-12-09T01:51:12Z") == iso)
        #expect(CWADateParser.parse("2026-12-09T03:51:12+02:00") == iso)
        let fractional = try #require(CWADateParser.parse("2026-12-09 01:51:12.500000"))
        #expect(abs(fractional.timeIntervalSince(iso) - 0.5) < 0.001)
        #expect(CWADateParser.parse("1813-01-28") != nil)
        #expect(CWADateParser.parse("") == nil)
        #expect(CWADateParser.parse("yesterday") == nil)
        #expect(CWADateParser.parse("2026-12-09T01:51:12+00:00 trailing") == nil)
        #expect(CWADateParser.parsePublicationDate("0101-01-01T00:00:00+00:00") == nil)
        #expect(CWADateParser.parsePublicationDate("1813-01-28 00:00:00") != nil)
    }

    @Test func splitting() {
        #expect(ListSplitting.splitAuthors("A & B & C") == ["A", "B", "C"])
        #expect(ListSplitting.splitAuthors("") == [])
        #expect(ListSplitting.splitCalibreList("") == [])
        #expect(ListSplitting.splitCalibreList("a,b") == ["a", "b"])
        #expect(ListSplitting.splitCalibreList("Holmes, Sherlock,Mystery") == ["Holmes, Sherlock", "Mystery"])
        #expect(ListSplitting.splitCalibreList("a,,b") == ["a", "b"])
    }
}
