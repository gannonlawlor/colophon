import Foundation
import Testing
@testable import LibraryStore

/// A small library shaped like the seed: series, multi-author, comma tag, languages, archived.
enum Sample {
    static let base = Date(timeIntervalSince1970: 1_796_000_000) // 2026-11-29

    static func day(_ offset: Int, hour: Int = 12) -> Date {
        base.addingTimeInterval(TimeInterval(offset * 86_400 + hour * 3_600))
    }

    static let books: [BookInput] = [
        BookInput(id: 2, uuid: "u2", title: "Pride and Prejudice", titleSort: "Pride and Prejudice",
                  authors: ["Jane Austen"], authorSort: "Austen, Jane", tags: ["Love stories", "England -- Fiction"],
                  publishers: ["T. Egerton, Whitehall"], languages: ["English"],
                  comments: "<p>Elizabeth Bennet and Mr <b>Darcy</b>.</p>", dateAdded: day(0), isRead: true),
        BookInput(id: 3, uuid: "u3", title: "Emma", titleSort: "Emma", authors: ["Jane Austen"], authorSort: "Austen, Jane",
                  tags: ["Love stories"], languages: ["English"], dateAdded: day(0, hour: 14)),
        BookInput(id: 10, uuid: "u10", title: "The Hound of the Baskervilles", titleSort: "Hound of the Baskervilles, The",
                  authors: ["Arthur Conan Doyle"], authorSort: "Doyle, Arthur Conan", series: "Sherlock Holmes", seriesIndex: 5,
                  tags: ["Holmes, Sherlock", "Mystery"], languages: ["English"], dateAdded: day(1)),
        BookInput(id: 6, uuid: "u6", title: "A Study in Scarlet", titleSort: "Study in Scarlet, A",
                  authors: ["Arthur Conan Doyle"], authorSort: "Doyle, Arthur Conan", series: "Sherlock Holmes", seriesIndex: 1,
                  tags: ["Mystery"], languages: ["English"], dateAdded: day(2), isRead: true),
        BookInput(id: 12, uuid: "u12", title: "The Federalist Papers", titleSort: "Federalist Papers, The",
                  authors: ["Alexander Hamilton", "John Jay", "James Madison"], authorSort: "Hamilton, Alexander & Jay, John & Madison, James",
                  languages: ["English"], dateAdded: day(3)),
        BookInput(id: 21, uuid: "u21", title: "Don Quijote", titleSort: "Don Quijote", authors: ["Miguel de Cervantes Saavedra"],
                  authorSort: "Cervantes Saavedra, Miguel de", tags: ["Españoles"], languages: ["Spanish"], dateAdded: day(4)),
        BookInput(id: 20, uuid: "u20", title: "Moby Dick; Or, The Whale", titleSort: "Moby Dick; Or, The Whale",
                  authors: ["Herman Melville"], authorSort: "Melville, Herman", languages: ["English"], dateAdded: day(5), isArchived: true),
        BookInput(id: 32, uuid: "u32", title: "The war of the worlds", titleSort: "war of the worlds, The",
                  authors: ["H. G. Wells"], authorSort: "Wells, H. G.", series: "Wells Scientific Romances", seriesIndex: 1.5,
                  dateAdded: day(6)),
    ]

    static func store() throws -> LibraryStore {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks(books, generation: try store.beginGeneration())
        try store.applyEnrichment([
            EnrichmentInput(bookID: 2, source: .details, pubdate: day(-80_000), rating: 10, lastModified: day(0),
                            formats: [FormatInput(format: "epub", size: 608_641, modified: nil), FormatInput(format: "TXT", size: 772_386, modified: nil)]),
            EnrichmentInput(bookID: 10, source: .opds, pubdate: nil, formats: [FormatInput(format: "EPUB", size: 1, modified: nil)]),
            EnrichmentInput(bookID: 32, source: .opds, pubdate: nil, formats: [FormatInput(format: "PDF", size: 2, modified: nil)]),
        ])
        return store
    }
}

@Suite("store: upsert, delete detection, enrichment")
struct StoreWriteTests {
    @Test func upsertCountsAndIdempotence() throws {
        let store = try LibraryStore.inMemory()
        let first = try store.upsertBooks(Sample.books)
        #expect(first == UpsertResult(inserted: 8, updated: 0, unchanged: 0))
        let second = try store.upsertBooks(Sample.books)
        #expect(second == UpsertResult(inserted: 0, updated: 0, unchanged: 8))
        var changed = Sample.books[1]
        changed.title = "Emma (revised)"
        #expect(try store.upsertBooks([changed]) == UpsertResult(inserted: 0, updated: 1, unchanged: 0))
        #expect(try store.bookDetail(id: 3)?.item.title == "Emma (revised)")
        #expect(try store.totalBookCount() == 8)
    }

    @Test func relationsAreStored() throws {
        let store = try Sample.store()
        let federalist = try #require(try store.bookDetail(id: 12))
        #expect(federalist.authors.map(\.name) == ["Alexander Hamilton", "John Jay", "James Madison"])
        #expect(federalist.item.authors == "Alexander Hamilton & John Jay & James Madison")
        let hound = try #require(try store.bookDetail(id: 10))
        #expect(hound.tags.map(\.name) == ["Holmes, Sherlock", "Mystery"])
        #expect(hound.series?.name == "Sherlock Holmes")
        #expect(hound.item.seriesIndex == 5)
        let pride = try #require(try store.bookDetail(id: 2))
        #expect(pride.publishers.map(\.name) == ["T. Egerton, Whitehall"])
        #expect(pride.formats.map(\.format) == ["EPUB", "TXT"])
        #expect(pride.item.rating == 10)
        #expect(pride.enrichment.detailsAt != nil)
    }

    @Test func listingUpdateKeepsEnrichment() throws {
        let store = try Sample.store()
        var pride = Sample.books[0]
        pride.tags = ["Classics"]
        try store.upsertBooks([pride])
        let detail = try #require(try store.bookDetail(id: 2))
        #expect(detail.tags.map(\.name) == ["Classics"])
        #expect(detail.item.rating == 10)
        #expect(detail.formats.count == 2)
        #expect(try store.facetValues(.tag).contains { $0.name == "England -- Fiction" } == false, "tags no book uses are pruned")
    }

    @Test func deleteDetection() throws {
        let store = try Sample.store()
        let generation = try store.beginGeneration()
        // The server no longer lists Emma (3) or Moby Dick (20).
        try store.upsertBooks(Sample.books.filter { ![3, 20].contains($0.id) }, generation: generation)
        // A quick sync inserts a new book while the full pass runs; it must survive.
        try store.upsertBooks([BookInput(id: 40, uuid: "u40", title: "New", titleSort: "New", authors: ["Nobody"], authorSort: "Nobody", dateAdded: Sample.day(9))])
        #expect(try store.deleteBooks(notSeenIn: generation) == 2)
        #expect(try store.existingBookIDs(among: [3, 20, 40, 2]) == [2, 40])
        #expect(try store.search("Melville").isEmpty, "search rows of deleted books are gone")
        #expect(try store.facetValues(.author).contains { $0.name == "Herman Melville" } == false)
    }

    @Test func uuidMovedToANewID() throws {
        let store = try Sample.store()
        var moved = Sample.books[1]
        moved.id = 99
        try store.upsertBooks([moved])
        #expect(try store.existingBookIDs(among: [3, 99]) == [99])
    }

    @Test func enrichmentBookkeeping() throws {
        let store = try Sample.store()
        let needing = try store.booksNeedingDetails(refreshBefore: nil)
        #expect(!needing.contains { $0.id == 2 })
        #expect(needing.count == 7)
        #expect(needing.first?.id == 32, "newest first")
        // A listing change makes the details stale.
        var pride = Sample.books[0]
        pride.comments = "<p>Changed</p>"
        try store.upsertBooks([pride])
        #expect(try store.booksNeedingDetails(refreshBefore: nil).contains { $0.id == 2 })
        // Unavailable details are not refetched until the listing changes again.
        try store.markDetailsUnavailable(bookID: 2)
        #expect(!(try store.booksNeedingDetails(refreshBefore: nil).contains { $0.id == 2 }))
        // Old details are refreshed after the cut-off.
        #expect(try store.booksNeedingDetails(refreshBefore: Date().addingTimeInterval(60)).contains { $0.id == 2 })
    }

    @Test func exactTagsFromDetailsReplaceSplitTags() throws {
        let store = try Sample.store()
        try store.applyEnrichment([EnrichmentInput(bookID: 3, source: .details, pubdate: nil, formats: [], exactTags: ["Comedy, of manners"])])
        #expect(try store.bookDetail(id: 3)?.tags.map(\.name) == ["Comedy, of manners"])
        #expect(try store.search("manners").map(\.id) == [3])
    }

    @Test func enrichmentForUnknownBookIsIgnored() throws {
        let store = try Sample.store()
        try store.applyEnrichment([EnrichmentInput(bookID: 999, source: .opds, pubdate: nil, formats: [FormatInput(format: "EPUB", size: 1, modified: nil)])])
        #expect(try store.facetValues(.format).first { $0.name == "EPUB" }?.bookCount == 2)
    }

    @Test func identifiers() throws {
        let store = try Sample.store()
        try store.setIdentifiers([(type: "ISBN", value: "9780141439518"), (type: "goodreads", value: "1885")], bookID: 2)
        let detail = try #require(try store.bookDetail(id: 2))
        #expect(detail.identifiers == [IdentifierInfo(type: "goodreads", value: "1885"), IdentifierInfo(type: "isbn", value: "9780141439518")])
        #expect(detail.enrichment.identifiersAt != nil)
    }

    @Test func shelves() throws {
        let store = try Sample.store()
        try store.replaceShelves([
            ShelfInput(serverID: 1, kind: .regular, name: "Detective Fiction", isPublic: true, bookIDs: [6, 10, 999]),
            ShelfInput(serverID: 1, kind: .magic, name: "Recently Added", isPublic: false, icon: "⏰", bookIDs: nil),
            ShelfInput(serverID: 4, kind: .regular, name: "Editor Picks", isPublic: false, bookIDs: [2]),
        ])
        var shelves = try store.shelves()
        #expect(shelves.map(\.name) == ["Detective Fiction", "Editor Picks", "Recently Added"])
        #expect(shelves.first?.bookCount == 2, "unknown book ids are skipped")
        #expect(try store.bookDetail(id: 10)?.shelves.map(\.name) == ["Detective Fiction"])

        try store.replaceShelves([ShelfInput(serverID: 1, kind: .regular, name: "Detectives", isPublic: false, bookIDs: nil)])
        shelves = try store.shelves()
        #expect(shelves.map(\.name) == ["Detectives"])
        #expect(shelves.first?.bookCount == 2, "nil membership keeps what is stored")
        #expect(shelves.first?.isPublic == false)
    }

    @Test func eraseAll() throws {
        let store = try Sample.store()
        try store.setSyncValue("x", for: "k")
        try store.eraseAll()
        #expect(try store.totalBookCount() == 0)
        #expect(try store.syncValue("k") == nil)
        #expect(try store.currentGeneration() == 0)
        try store.upsertBooks(Sample.books)
        #expect(try store.totalBookCount() == 8)
    }

    @Test func syncState() throws {
        let store = try LibraryStore.inMemory()
        let date = Date(timeIntervalSince1970: 1_000)
        try store.setSyncDate(date, for: "d")
        #expect(try store.syncDate("d") == date)
        try store.setSyncValue(nil, for: "d")
        #expect(try store.syncDate("d") == nil)
    }

    @Test func fileDatabaseLocation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("colophon-test-\(UUID().uuidString)/library.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let store = try LibraryStore(url: url)
            try store.upsertBooks(Sample.books)
        }
        #expect(try LibraryStore(url: url).totalBookCount() == 8)
        let fallback = try LibraryStore.defaultDatabaseURL(appGroupIdentifier: nil)
        #expect(fallback.lastPathComponent == "library.sqlite")
    }
}
