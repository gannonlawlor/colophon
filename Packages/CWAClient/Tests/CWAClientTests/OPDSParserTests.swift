import Foundation
import Testing
@testable import CWAClient

@Suite("OPDS parser")
struct OPDSParserTests {
    @Test func searchEntryCarriesFormatsSizesAndPubdate() throws {
        let feed = try OPDSParser().parse(try Fixtures.data("bookdata/opds_search_pride.xml"))
        #expect(feed.entries.count == 1)
        let entry = try #require(feed.entries.first)
        #expect(entry.authors == ["Jane Austen"])
        #expect(entry.languages == ["eng"])
        let book = try #require(OPDSBookEntry(entry: entry))
        #expect(book.uuid == "126d40a1-acac-4e85-b6b5-5e046f89c9a4")
        #expect(book.bookID == 2)
        #expect(book.formats == [
            RemoteFormat(format: "EPUB", size: 608_641, modified: CWADateParser.parse("2026-12-09T01:51:12+00:00")),
            RemoteFormat(format: "TXT", size: 772_386, modified: CWADateParser.parse("2026-12-09T01:51:12+00:00")),
        ])
        #expect(book.pubdate == CWADateParser.parse("1813-01-28T00:00:00+00:00"))
        #expect(book.tags.count == 7, "custom-column categories are not tags")
        #expect(!book.tags.contains("Happy"))
    }

    @Test func newFeedPage() throws {
        let feed = try OPDSParser().parse(try Fixtures.data("opds/opds_new_editor.xml"))
        let books = feed.entries.compactMap(OPDSBookEntry.init(entry:))
        #expect(books.count == 34)
        #expect(books.allSatisfy { $0.bookID != nil })
        let gettysburg = try #require(books.first { $0.bookID == 34 })
        #expect(gettysburg.formats.map(\.format) == ["PDF"])
        let frankenstein = try #require(books.first { $0.bookID == 18 })
        #expect(Set(frankenstein.formats.map(\.format)) == ["EPUB", "PDF"])
        #expect(feed.nextHref == nil, "a short last page has no next link")
    }

    @Test func shelfIndex() throws {
        let feed = try OPDSParser().parse(try Fixtures.data("shelves/opds_shelfindex_admin.xml"))
        let shelves = feed.entries.compactMap { RemoteShelf(entry: $0, kind: .regular) }
        #expect(shelves == [
            RemoteShelf(id: 1, kind: .regular, name: "Detective Fiction", isPublic: true),
            RemoteShelf(id: 3, kind: .regular, name: "Favourites", isPublic: false),
            RemoteShelf(id: 2, kind: .regular, name: "To Read", isPublic: false),
        ])
        let editor = try OPDSParser().parse(try Fixtures.data("shelves/opds_shelfindex_editor.xml"))
        let editorShelves = editor.entries.compactMap { RemoteShelf(entry: $0, kind: .regular) }
        #expect(editorShelves.contains { $0.name == "Editor Picks" && !$0.isPublic })
        #expect(editorShelves.contains { $0.name == "Detective Fiction" && $0.isPublic })
    }

    @Test func magicShelfIndexStripsSuffixAndIcon() throws {
        let feed = try OPDSParser().parse(try Fixtures.data("shelves/opds_magicshelfindex.xml"))
        let shelves = feed.entries.compactMap { RemoteShelf(entry: $0, kind: .magic) }
        #expect(shelves.count == 6)
        let reading = try #require(shelves.first { $0.id == 3 })
        #expect(reading.name == "Currently Reading")
        #expect(reading.icon == "📖")
        #expect(shelves.contains { $0.name == "Doyle (magic)" && $0.id == 6 })
    }

    /// NextGen's entries carry `<calibre:id>` after the Atom `<id>` (recorded shape, 4.1.121). Read as
    /// the entry's id, it made every book in every feed unreadable.
    @Test func nextGenExtensionElementsDoNotReplaceAtomOnes() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:dcterms="http://purl.org/dc/terms/"
              xmlns:calibre="http://calibre.kovidgoyal.net/2009/metadata" xmlns:cwng="urn:cwng:opds:1">
          <entry>
            <title>A Study in Scarlet</title>
            <id>urn:uuid:54477ba1-3c78-4d38-b906-26ba7ca3150e</id>
            <calibre:id>6</calibre:id>
            <cwng:read_status>unread</cwng:read_status>
            <author><name>Arthur Conan Doyle</name></author>
            <published>1995-04-02T00:00:00+00:00</published>
            <dcterms:language>eng</dcterms:language>
            <calibre:series>Sherlock Holmes</calibre:series>
            <dcterms:title>Not the title</dcterms:title>
            <link rel="http://opds-spec.org/acquisition" href="/opds/download/6/epub/"
                  length="384242" mtime="2026-12-30T15:56:30+00:00" type="application/epub+zip"/>
          </entry>
        </feed>
        """
        let entry = try #require(try OPDSParser().parse(Data(xml.utf8)).entries.first)
        let book = try #require(OPDSBookEntry(entry: entry))
        #expect(book.uuid == "54477ba1-3c78-4d38-b906-26ba7ca3150e")
        #expect(book.bookID == 6)
        #expect(book.title == "A Study in Scarlet")
        #expect(book.languageCodes == ["eng"])
        #expect(book.formats.map(\.format) == ["EPUB"])
    }

    @Test func nextGenSmartShelfSuffixIsStripped() throws {
        let entry = OPDSEntry(id: "/opds/magicshelf/8", title: "⏰ Recently Added (Smart shelves)", authors: [], published: nil,
                              updated: nil, languages: [], categories: [], summary: nil, links: [])
        let shelf = try #require(RemoteShelf(entry: entry, kind: .magic))
        #expect(shelf.name == "Recently Added")
        #expect(shelf.icon == "⏰")
    }

    @Test func shelfContents() throws {
        let feed = try OPDSParser().parse(try Fixtures.data("shelves/opds_shelf_1.xml"))
        let books = feed.entries.compactMap(OPDSBookEntry.init(entry:))
        #expect(books.count == 6)
        #expect(books.first?.title == "A Study in Scarlet")
        #expect(books.first?.bookID == 6)
    }

    @Test func emptyMagicShelf() throws {
        let feed = try OPDSParser().parse(try Fixtures.data("shelves/opds_magicshelf_3.xml"))
        #expect(feed.entries.isEmpty)
    }

    @Test func notAFeed() throws {
        #expect(throws: CWAError.self) { try OPDSParser().parse(try Fixtures.data("auth/login_get.html")) }
        #expect(throws: CWAError.self) { try OPDSParser().parse(Data("{}".utf8)) }
    }

    @Test func linkPathsBelowAPrefix() {
        #expect(OPDSBookEntry.downloadPath("/calibre/opds/download/12/epub/")! == (12, "EPUB"))
        #expect(OPDSBookEntry.coverID("/calibre/opds/cover/12") == 12)
        #expect(OPDSBookEntry.downloadPath("/opds/cover/2") == nil)
    }
}
