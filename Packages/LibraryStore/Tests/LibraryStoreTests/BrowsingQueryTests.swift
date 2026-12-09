import Foundation
import Testing
@testable import LibraryStore

@Suite("store: windowed lists and recently added facts")
struct BrowsingQueryTests {
    let store: LibraryStore

    init() throws {
        store = try Sample.store()
    }

    @Test func idsFollowTheQueryOrder() throws {
        for sort in BookSort.allCases {
            for ascending in [true, false] {
                let query = BookQuery(sort: sort, ascending: ascending)
                #expect(try store.bookIDs(matching: query) == store.books(matching: query, limit: 100).map(\.id), "\(sort) \(ascending)")
            }
        }
        var query = BookQuery(searchText: "austen")
        #expect(Set(try store.bookIDs(matching: query)) == [2, 3])
        query.searchText = "\""
        #expect(try store.bookIDs(matching: query).isEmpty, "token-less search matches nothing")
    }

    @Test func rowsByIDKeepTheRequestedOrder() throws {
        let rows = try store.books(ids: [10, 999, 2, 6])
        #expect(rows.map(\.id) == [10, 2, 6], "unknown ids are skipped")
        #expect(rows.first?.seriesName == "Sherlock Holmes")
        #expect(try store.books(ids: []).isEmpty)
        #expect(try store.books(ids: [2]).first?.lastModified == Sample.day(0), "last modified from details")
    }

    @Test func filterByExplicitBookIDs() throws {
        var query = BookQuery(sort: .title, ascending: true)
        query.filter.bookIDs = [10, 6, 20, 999]
        #expect(try store.bookIDs(matching: query) == [10, 6], "archived hidden, unknown skipped, sorted")
        query.filter.bookIDs = []
        #expect(try store.bookIDs(matching: query).isEmpty)
        query.filter.bookIDs = nil
        #expect(try store.bookIDs(matching: query).count == 7)
    }

    @Test func countAddedAfter() throws {
        #expect(try store.bookCount(addedAfter: Sample.day(4)) == 2)
        #expect(try store.bookCount(addedAfter: Sample.day(100)) == 0)
        #expect(try store.newestDateAdded() == Sample.day(6))
        #expect(try LibraryStore.inMemory().newestDateAdded() == nil)
    }

    @Test func recentlyAddedCarriesMetadataFacts() throws {
        try store.setIdentifiers([(type: "isbn", value: "1")], bookID: 2)
        let entries = try store.recentlyAdded(limit: 100).flatMap(\.entries)
        let pride = try #require(entries.first { $0.id == 2 })
        #expect(pride.facts == MetadataFacts(hasCover: true, hasDescription: true, tagCount: 2, hasSeries: false, identifierCount: 1, identifiersLoaded: true))
        let wells = try #require(entries.first { $0.id == 32 })
        #expect(wells.facts == MetadataFacts(hasCover: true, hasDescription: false, tagCount: 0, hasSeries: true, identifierCount: 0, identifiersLoaded: false))
    }

    @Test func emptyHTMLIsNoDescription() throws {
        var emma = Sample.books[1]
        emma.comments = "<p> </p>"
        try store.upsertBooks([emma])
        let entry = try #require(try store.recentlyAdded(limit: 100).flatMap(\.entries).first { $0.id == 3 })
        #expect(!entry.facts.hasDescription)
    }

    @Test func observedIDsYieldOnEveryChange() async throws {
        var iterator = store.observeBookIDs(matching: BookQuery(sort: .title, ascending: true)).makeAsyncIterator()
        let first = try #require(try await iterator.next())
        #expect(first.first == 21)
        // A change that keeps the order still yields, so lists reload their visible rows.
        var emma = Sample.books[1]
        emma.authors = ["J. Austen"]
        try store.upsertBooks([emma])
        #expect(try await iterator.next() == first)
    }

    @Test func syntheticLibraryIsDeterministic() throws {
        let a = SyntheticLibrary.books(count: 50)
        let b = SyntheticLibrary.books(count: 50)
        #expect(a == b)
        #expect(Set(a.map(\.id)).count == 50)
        #expect(a.contains { $0.series != nil })
        #expect(a.contains { !$0.hasCover })
    }
}

/// The Phase 2 "thousands of books" check: 5,000 synthetic books, timed with the queries the
/// list screens run. Thresholds are generous (debug builds, shared CI machines); the measured
/// numbers are printed for STATUS.md.
@Suite("store: performance with 5,000 books", .serialized)
struct LargeLibraryPerformanceTests {
    static let count = 5_000

    func time<T>(_ label: String, repeat times: Int = 5, _ body: () throws -> T) rethrows -> (T, Double) {
        var result = try body() // warm-up
        let clock = ContinuousClock()
        var best = Duration.seconds(1_000)
        for _ in 0..<times {
            let start = clock.now
            result = try body()
            best = min(best, clock.now - start)
        }
        let ms = Double(best.components.attoseconds) / 1e15 + Double(best.components.seconds) * 1_000
        print("PERF \(label): \(String(format: "%.2f", ms)) ms")
        return (result, ms)
    }

    @Test func listQueriesStayFast() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("colophon-perf-\(UUID().uuidString)/library.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try LibraryStore(url: url)
        let clock = ContinuousClock()
        let start = clock.now
        try store.addSyntheticBooks(count: Self.count)
        print("PERF insert \(Self.count) books: \(clock.now - start)")
        #expect(try store.totalBookCount() == Self.count)

        for sort in BookSort.allCases {
            let (ids, ms) = try time("ids sorted by \(sort)") { try store.bookIDs(matching: BookQuery(sort: sort, ascending: true)) }
            #expect(ids.count > 4_800)
            #expect(ms < 250, "ids by \(sort)")
        }
        let ids = try store.bookIDs(matching: BookQuery(sort: .title, ascending: true))
        let (page, pageMs) = try time("one page of 60 rows by id") { try store.books(ids: Array(ids[2_400..<2_460])) }
        #expect(page.count == 60)
        #expect(pageMs < 20)

        let (hits, searchMs) = try time("search 'gard' ids") { try store.bookIDs(matching: BookQuery(searchText: "gard")) }
        #expect(!hits.isEmpty)
        #expect(searchMs < 100)

        var filtered = BookQuery(sort: .author, ascending: true)
        filtered.filter.tagIDs = [try #require(try store.facetValues(.tag).first { $0.name == "Fiction" }?.valueID)]
        filtered.filter.read = .unread
        filtered.searchText = "the"
        let (_, filterMs) = try time("search + tag + unread, by author") { try store.bookIDs(matching: filtered) }
        #expect(filterMs < 100)

        let (authors, facetMs) = try time("author facet values") { try store.facetValues(.author) }
        #expect(authors.count > 500)
        #expect(facetMs < 200)

        let (_, countMs) = try time("count") { try store.bookCount(matching: BookQuery()) }
        #expect(countMs < 50)

        let (sections, recentMs) = try time("recently added 300 with facts") { try store.recentlyAdded(limit: 300) }
        #expect(sections.flatMap(\.entries).count == 300)
        #expect(recentMs < 100)
    }
}

@Suite("store: tag names")
struct TagNameTests {
    @Test func tagsPerBookInOrder() throws {
        let store = try Sample.store()
        let tags = try store.tagNames(bookIDs: [2, 10, 12])
        #expect(tags[2] == ["Love stories", "England -- Fiction"])
        #expect(tags[10] == ["Holmes, Sherlock", "Mystery"])
        #expect(tags[12] == nil)
        #expect(try store.tagNames(bookIDs: []).isEmpty)
    }
}
