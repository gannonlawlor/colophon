import Foundation
import Testing
@testable import LibraryStore

@Suite("store: search browse and live suggestions")
struct SearchSuggestionsTests {
    private func makeBook(
        id: Int,
        title: String,
        authors: [String],
        series: String? = nil,
        seriesIndex: Double? = nil,
        tags: [String] = [],
        isArchived: Bool = false
    ) -> BookInput {
        BookInput(
            id: id,
            uuid: "u-\(id)",
            title: title,
            titleSort: title,
            authors: authors,
            authorSort: authors.first ?? "",
            series: series,
            seriesIndex: seriesIndex,
            tags: tags,
            dateAdded: Date(timeIntervalSince1970: Double(id) * 1000),
            isArchived: isArchived
        )
    }

    @Test func browseOverviewOrdersByNonArchivedBookCount() throws {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks([
            makeBook(id: 1, title: "Pride and Prejudice", authors: ["Jane Austen"], tags: ["Classics", "Romance"]),
            makeBook(id: 2, title: "Emma", authors: ["Jane Austen"], tags: ["Classics"]),
            makeBook(id: 3, title: "A Study in Scarlet", authors: ["Arthur Conan Doyle"], series: "Sherlock Holmes", seriesIndex: 1, tags: ["Classics", "Mystery"]),
            makeBook(id: 4, title: "The Sign of the Four", authors: ["Arthur Conan Doyle"], series: "Sherlock Holmes", seriesIndex: 2, tags: ["Mystery"]),
            makeBook(id: 5, title: "The Hound of the Baskervilles", authors: ["Arthur Conan Doyle"], series: "Sherlock Holmes", seriesIndex: 5, tags: ["Mystery"]),
            makeBook(id: 6, title: "Archived Only", authors: ["Ghost Author"], series: "Ghost Series", seriesIndex: 1, tags: ["Ghost Tag"], isArchived: true),
        ])

        let overview = try store.searchBrowseOverview()
        #expect(overview.totalBooks == 6)
        #expect(overview.popularTags.map(\.name) == ["Classics", "Mystery", "Romance"])
        #expect(overview.popularTags.first?.bookCount == 3)
        #expect(overview.topSeries.map(\.name) == ["Sherlock Holmes"])
        #expect(overview.topSeries.first?.bookCount == 3)
        #expect(overview.topAuthors.map(\.name) == ["Arthur Conan Doyle", "Jane Austen"])
        #expect(overview.topAuthors.first?.bookCount == 3)
    }

    @Test func suggestionsMatchAuthorsSeriesAndTagsWithPrefixAndWordBoundaryRanking() throws {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks([
            makeBook(id: 1, title: "Pride and Prejudice", authors: ["Jane Austen"], tags: ["Classics", "Historical Fiction"]),
            makeBook(id: 2, title: "Emma", authors: ["Jane Austen"], tags: ["Classics"]),
            makeBook(id: 3, title: "Austin Stories", authors: ["Austenwood Press"], tags: ["Fiction"]),
            makeBook(id: 4, title: "A Study in Scarlet", authors: ["Arthur Conan Doyle"], series: "Sherlock Holmes", seriesIndex: 1, tags: ["Holmes, Sherlock", "Mystery"]),
            makeBook(id: 5, title: "Archived Work", authors: ["Austen Archived"], series: "Holmes Archived", seriesIndex: 1, tags: ["Holmes Archived"], isArchived: true),
        ])

        let austen = try store.searchSuggestions(matching: "austen")
        // Prefix match ("Austenwood Press") ranks before word-boundary match ("Jane Austen"); archived excluded.
        #expect(austen.authors.map(\.name) == ["Austenwood Press", "Jane Austen"])
        #expect(austen.series.isEmpty)
        #expect(austen.tags.isEmpty)

        let holmes = try store.searchSuggestions(matching: "holmes")
        #expect(holmes.series.map(\.name) == ["Sherlock Holmes"])
        #expect(holmes.tags.map(\.name) == ["Holmes, Sherlock"])

        let blank = try store.searchSuggestions(matching: "   ")
        #expect(blank.isEmpty)
    }

    @Test func suggestionsMatchDiacriticInsensitively() throws {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks([
            makeBook(id: 1, title: "One Hundred Years", authors: ["Gabriel García Márquez"], tags: ["Magical Realism"]),
        ])

        let match = try store.searchSuggestions(matching: "garcia")
        #expect(match.authors.map(\.name) == ["Gabriel García Márquez"])
    }

    @Test func suggestionsStayFastAtFiveThousandBooks() throws {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks(SyntheticLibrary.books(count: 5_000))

        let start = ContinuousClock.now
        let overview = try store.searchBrowseOverview()
        let suggestions = try store.searchSuggestions(matching: "gar")
        let elapsed = ContinuousClock.now - start

        #expect(overview.totalBooks == 5_000)
        #expect(!overview.popularTags.isEmpty)
        #expect(!suggestions.isEmpty || !overview.topAuthors.isEmpty)
        #expect(elapsed < .seconds(1), "browse + suggestions should stay well under a second at 5,000 books: \(elapsed)")
    }
}
