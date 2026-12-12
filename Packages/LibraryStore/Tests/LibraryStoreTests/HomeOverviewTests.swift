import Foundation
import Testing
@testable import LibraryStore

@Suite("store: the Home screen's sections")
struct HomeOverviewTests {
    let store: LibraryStore

    init() throws {
        store = try Sample.store()
    }

    @Test func newestBooksWithoutArchivedOnes() throws {
        let overview = try store.homeOverview()
        #expect(overview.totalBooks == 8, "archived books count towards the total")
        #expect(overview.recentlyAdded.map(\.id) == [32, 21, 12, 6, 10, 3, 2], "newest first; Moby Dick is archived")
        var limits = HomeOverviewLimits()
        limits.recentlyAdded = 2
        #expect(try store.homeOverview(limits: limits).recentlyAdded.map(\.id) == [32, 21])
    }

    @Test func seriesByTheirNewestBookShownByTheirFirst() throws {
        let series = try store.homeOverview().series
        #expect(series.map(\.series.name) == ["Wells Scientific Romances", "Sherlock Holmes"])
        #expect(series.map(\.bookCount) == [1, 2])
        #expect(series.map(\.firstBook.id) == [32, 6], "A Study in Scarlet is book 1, although added after book 5")
    }

    @Test func mostUsedTagsWithUnreadBooksFirst() throws {
        var limits = HomeOverviewLimits()
        limits.tags = 2
        let tags = try store.homeOverview(limits: limits).tags
        #expect(tags.map(\.tag.name) == ["Love stories", "Mystery"], "by book count, then name")
        #expect(tags.map(\.bookCount) == [2, 2])
        #expect(tags.map { $0.books.map(\.id) } == [[3, 2], [10, 6]], "unread before read")
        limits.tags = 3
        #expect(try store.homeOverview(limits: limits).tags.map(\.tag.name).last == "England -- Fiction")
    }

    @Test func aTagsPickIsStableForASeedAndCoversTheTag() throws {
        let store = try LibraryStore.inMemory()
        let books = (1...60).map { id in
            BookInput(id: id, uuid: "u\(id)", title: "Book \(id)", titleSort: "Book \(id)", authors: ["A"], authorSort: "A",
                      tags: ["Fiction"], languages: ["English"], dateAdded: Sample.day(id))
        }
        try store.upsertBooks(books, generation: try store.beginGeneration())
        let first = try #require(try store.homeOverview(seed: 1).tags.first)
        #expect(first.bookCount == 60 && first.books.count == 12)
        #expect(try store.homeOverview(seed: 1).tags.first?.books == first.books, "same seed, same pick")
        #expect(try store.homeOverview(seed: 2).tags.first?.books != first.books, "another day, another pick")
        #expect(first.books.map(\.id) != Array(1...12), "not simply the first ids")
    }

    @Test func archivedBooksAreLeftOutOfSeriesAndTags() throws {
        var hound = try #require(Sample.books.first { $0.id == 10 })
        hound.isArchived = true
        var study = try #require(Sample.books.first { $0.id == 6 })
        study.isArchived = true
        try store.upsertBooks([hound, study])
        let overview = try store.homeOverview()
        #expect(overview.series.map(\.series.name) == ["Wells Scientific Romances"], "a series with only archived books is gone")
        #expect(!overview.tags.contains { $0.tag.name == "Mystery" })
    }

    @Test func anEmptyLibraryHasNothing() throws {
        #expect(try LibraryStore.inMemory().homeOverview() == .empty)
    }

    @Test func favoritesSectionUsesPrivateFavoritesShelfAndExcludesArchived() throws {
        // Public and magic shelves named Favorites are ignored.
        try store.replaceShelves([
            ShelfInput(serverID: 1, kind: .regular, name: "Favorites", isPublic: true, bookIDs: [2]),
            ShelfInput(serverID: 2, kind: .magic, name: "Favorites", isPublic: false, bookIDs: nil),
        ])
        #expect(try store.favoritesShelf() == nil)
        #expect(try store.homeOverview().favorites.isEmpty)

        // Private "Favourites" (British spelling) is recognized; archived book 20 (Moby Dick) is excluded from Home.
        try store.replaceShelves([
            ShelfInput(serverID: 1, kind: .regular, name: "Favorites", isPublic: true, bookIDs: [2]),
            ShelfInput(serverID: 3, kind: .regular, name: "Favourites", isPublic: false, bookIDs: [10, 20, 2]),
        ])
        let overview = try store.homeOverview()
        #expect(overview.favoritesShelf?.serverID == 3)
        #expect(overview.favorites.map(\.id) == [10, 2])
        #expect(try store.favoriteBookIDs() == [10, 20, 2])

        // If both private "Favorites" and "Favourites" exist, "Favorites" wins.
        try store.replaceShelves([
            ShelfInput(serverID: 3, kind: .regular, name: "Favourites", isPublic: false, bookIDs: [10]),
            ShelfInput(serverID: 4, kind: .regular, name: "Favorites", isPublic: false, bookIDs: [32]),
        ])
        #expect(try store.favoritesShelf()?.serverID == 4)
        #expect(try store.homeOverview().favorites.map(\.id) == [32])
    }

    @Test func observationYieldsAgainAfterAChange() async throws {
        var iterator = store.observeHomeOverview().makeAsyncIterator()
        let first = try #require(try await iterator.next())
        #expect(first.recentlyAdded.first?.id == 32)
        try store.upsertBooks([BookInput(id: 40, uuid: "u40", title: "New", titleSort: "New", authors: ["A"], authorSort: "A",
                                         languages: ["English"], dateAdded: Sample.day(9))])
        let second = try #require(try await iterator.next())
        #expect(second.recentlyAdded.first?.id == 40)
    }

    /// Home reads this on every library change. `COLOPHON_PERF_BOOKS` sets the size (5,000
    /// by default, as the other store performance tests; docs/PERFORMANCE.md has 20,000).
    @Test func staysFastInALargeLibrary() throws {
        let count = Int(ProcessInfo.processInfo.environment["COLOPHON_PERF_BOOKS"] ?? "") ?? 5_000
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("colophon-home-\(UUID().uuidString)/library.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let large = try LibraryStore(url: url)
        try large.addSyntheticBooks(count: count)
        _ = try large.homeOverview(seed: 1) // warm-up
        let clock = ContinuousClock()
        var best = Duration.seconds(1_000)
        var overview = HomeOverview.empty
        for seed in 2..<7 {
            let start = clock.now
            overview = try large.homeOverview(seed: seed)
            best = min(best, clock.now - start)
        }
        let ms = Double(best.components.attoseconds) / 1e15 + Double(best.components.seconds) * 1_000
        print("PERF home overview of \(count) books: \(String(format: "%.2f", ms)) ms")
        #expect(overview.recentlyAdded.count == 20 && overview.tags.count == 3 && !overview.series.isEmpty)
        #expect(ms < Double(count) / 5_000 * 60, "one read for every Home section")
    }
}
