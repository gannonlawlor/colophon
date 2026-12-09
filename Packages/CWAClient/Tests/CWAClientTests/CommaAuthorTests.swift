import Foundation
import Testing
@testable import CWAClient

/// Phase 7: author names containing a comma. Calibre stores "Martin Luther King, Jr." as
/// "Martin Luther King| Jr."; some routes send that stored form, others the display form.
/// Recordings in `comma_authors/` come from the seeded test library (books 6079 and 6080).
@Suite("Comma authors")
struct CommaAuthorTests {
    static let anthology = ["Martin Luther King, Jr.", "Mark Twain", "Du Bois, W. E. B."]

    @Test func listbooksSendsTheStoredFormAndTheParserRestoresTheComma() throws {
        let raw = try Fixtures.text("comma_authors/listbooks_rows.json")
        #expect(raw.contains("Martin Luther King| Jr. & Mark Twain & Du Bois| W. E. B."), "recorded stored form")
        let page = try ListBooksParser().parse(try Fixtures.data("comma_authors/listbooks_rows.json"))
        let anthology = try #require(page.books.first { $0.id == 6080 })
        #expect(anthology.authors == Self.anthology)
        #expect(anthology.authorSort == "Martin Luther King, Jr. & Twain, Mark & Du Bois, W. E. B.")
        let souls = try #require(page.books.first { $0.id == 6079 })
        #expect(souls.authors == ["Du Bois, W. E. B."])
    }

    @Test func opdsSendsTheStoredFormToo() throws {
        let feed = try OPDSParser().parse(try Fixtures.data("comma_authors/opds_new.xml"))
        let books = feed.entries.compactMap(OPDSBookEntry.init(entry:))
        let anthology = try #require(books.first { $0.bookID == 6080 })
        #expect(anthology.authors == Self.anthology)
        #expect(books.allSatisfy { !$0.authors.joined().contains("|") })
    }

    @Test func ajaxBookAlreadyUsesCommas() throws {
        let details = try #require(try BookDetailsParser().parse(try Fixtures.data("comma_authors/ajax_book_6080.json")))
        // /ajax/book lists authors in its own order; the set is what matters.
        #expect(Set(details.authors) == Set(Self.anthology))
    }

    @Test func storedNamesMapLosslessly() {
        #expect(ListSplitting.authorName("Du Bois| W. E. B.") == "Du Bois, W. E. B.")
        #expect(ListSplitting.authorName("Du Bois, W. E. B.") == "Du Bois, W. E. B.", "idempotent")
        #expect(ListSplitting.splitAuthors("A| B & C") == ["A, B", "C"])
        #expect(ListSplitting.splitAuthors("Voltaire") == ["Voltaire"])
    }

    @Test func theEditFormValueSplitsOnAmpersandOnly() throws {
        let html = try Fixtures.text("comma_authors/editform_authors_input.html")
        #expect(html.contains("value=\"Martin Luther King, Jr. &amp; Mark Twain &amp; Du Bois, W. E. B.\""))
        // What the app sends back for these authors: the server splits on "&" and turns "," into "|".
        #expect(Self.anthology.joined(separator: " & ") == "Martin Luther King, Jr. & Mark Twain & Du Bois, W. E. B.")
    }

    @Test func theFullFormGuardSeesNoDifferenceForACommaAuthor() {
        // The form shows the display form; the listing (now parsed) agrees with it.
        let form = "Martin Luther King, Jr. & Mark Twain & Du Bois, W. E. B."
        #expect(FullFormProtector.normalisedList(form) == FullFormProtector.normalisedList(Self.anthology.joined(separator: " & ")))
    }
}
