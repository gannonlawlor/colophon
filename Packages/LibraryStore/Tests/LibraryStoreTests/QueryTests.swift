import Foundation
import Testing
@testable import LibraryStore

@Suite("store: queries")
struct QueryTests {
    let store: LibraryStore

    init() throws {
        store = try Sample.store()
        try store.replaceShelves([ShelfInput(serverID: 1, kind: .regular, name: "Detective Fiction", isPublic: true, bookIDs: [6, 10])])
    }

    func ids(_ query: BookQuery) throws -> [Int] {
        try store.books(matching: query).map(\.id)
    }

    func facetID(_ kind: FacetKind, _ name: String) throws -> Int64 {
        try #require(try store.facetValues(kind).first { $0.name == name }?.valueID)
    }

    // MARK: Sorts

    @Test func sortByDateAdded() throws {
        #expect(try ids(BookQuery()) == [32, 21, 12, 6, 10, 3, 2], "newest first, archived hidden")
        #expect(try ids(BookQuery(sort: .dateAdded, ascending: true)) == [2, 3, 10, 6, 12, 21, 32])
    }

    @Test func sortByTitleUsesTitleSort() throws {
        #expect(try ids(BookQuery(sort: .title, ascending: true)) == [21, 3, 12, 10, 2, 6, 32])
        #expect(try ids(BookQuery(sort: .title, ascending: false)) == [32, 6, 2, 10, 12, 3, 21])
    }

    @Test func sortByAuthorThenTitle() throws {
        #expect(try ids(BookQuery(sort: .author, ascending: true)) == [3, 2, 21, 10, 6, 12, 32])
        #expect(try ids(BookQuery(sort: .author, ascending: false)) == [32, 12, 6, 10, 21, 2, 3])
    }

    @Test func sortBySeriesKeepsBooksWithoutSeriesLast() throws {
        let ascending = try ids(BookQuery(sort: .series, ascending: true))
        #expect(Array(ascending.prefix(3)) == [6, 10, 32])
        let descending = try ids(BookQuery(sort: .series, ascending: false))
        #expect(Array(descending.prefix(3)) == [32, 10, 6])
        #expect(Set(descending.suffix(4)) == [2, 3, 12, 21])
    }

    @Test func paging() throws {
        let all = try ids(BookQuery())
        let first = try store.books(matching: BookQuery(), limit: 3, offset: 0).map(\.id)
        let second = try store.books(matching: BookQuery(), limit: 3, offset: 3).map(\.id)
        #expect(first + second == Array(all.prefix(6)))
    }

    // MARK: Filters

    @Test func filterByAuthor() throws {
        var query = BookQuery()
        query.filter.authorIDs = [try facetID(.author, "Jane Austen")]
        #expect(Set(try ids(query)) == [2, 3])
        query.filter.authorIDs.insert(try facetID(.author, "John Jay"))
        #expect(Set(try ids(query)) == [2, 3, 12], "authors match any")
    }

    @Test func aCommaAuthorIsOneFacetValueSharedAcrossBooks() throws {
        // Phase 7: as the client parses "Martin Luther King| Jr. & Mark Twain & Du Bois| W. E. B.".
        try store.upsertBooks([
            BookInput(id: 6079, uuid: "u6079", title: "The Souls of Black Folk", titleSort: "Souls of Black Folk, The",
                      authors: ["Du Bois, W. E. B."], authorSort: "Du Bois, W. E. B.", dateAdded: Sample.day(20)),
            BookInput(id: 6080, uuid: "u6080", title: "Comma Author Anthology", titleSort: "Comma Author Anthology",
                      authors: ["Martin Luther King, Jr.", "Mark Twain", "Du Bois, W. E. B."],
                      authorSort: "Martin Luther King, Jr. & Twain, Mark & Du Bois, W. E. B.", dateAdded: Sample.day(21)),
        ])
        let authors = try store.facetValues(.author)
        #expect(authors.first { $0.name == "Du Bois, W. E. B." }?.bookCount == 2)
        #expect(authors.contains { $0.name == "Martin Luther King, Jr." })
        #expect(!authors.contains { ["Du Bois", "W. E. B.", "Martin Luther King", "Jr."].contains($0.name) }, "never split on the comma")
        var query = BookQuery()
        query.filter.authorIDs = [try facetID(.author, "Du Bois, W. E. B.")]
        #expect(Set(try ids(query)) == [6079, 6080])
        let detail = try #require(try store.bookDetail(id: 6080))
        #expect(detail.authors.map(\.name) == ["Martin Luther King, Jr.", "Mark Twain", "Du Bois, W. E. B."], "order kept")
        #expect(try store.search("Bois").map(\.id).contains(6079))
    }

    @Test func filterBySeries() throws {
        var query = BookQuery(sort: .series, ascending: true)
        query.filter.seriesIDs = [try facetID(.series, "Sherlock Holmes")]
        #expect(try ids(query) == [6, 10])
    }

    @Test func filterByTagsRequiresAll() throws {
        var query = BookQuery()
        query.filter.tagIDs = [try facetID(.tag, "Mystery")]
        #expect(Set(try ids(query)) == [6, 10])
        query.filter.tagIDs.insert(try facetID(.tag, "Holmes, Sherlock"))
        #expect(try ids(query) == [10])
    }

    @Test func filterByLanguagePublisherFormat() throws {
        var query = BookQuery()
        query.filter.languageIDs = [try facetID(.language, "Spanish")]
        #expect(try ids(query) == [21])
        query = BookQuery()
        query.filter.publisherIDs = [try facetID(.publisher, "T. Egerton, Whitehall")]
        #expect(try ids(query) == [2])
        query = BookQuery()
        query.filter.formats = ["epub"]
        #expect(Set(try ids(query)) == [2, 10])
        query.filter.formats = ["PDF", "TXT"]
        #expect(Set(try ids(query)) == [2, 32])
    }

    @Test func filterByReadState() throws {
        var query = BookQuery()
        query.filter.read = .read
        #expect(Set(try ids(query)) == [2, 6])
        query.filter.read = .unread
        #expect(Set(try ids(query)) == [3, 10, 12, 21, 32])
    }

    @Test func filterByArchived() throws {
        var query = BookQuery()
        query.filter.archived = .only
        #expect(try ids(query) == [20])
        query.filter.archived = .include
        #expect(try ids(query).count == 8)
        #expect(BookFilter().archived == .hide)
    }

    @Test func filterByShelf() throws {
        let shelf = try #require(try store.shelves().first)
        var query = BookQuery()
        query.filter.shelfID = shelf.id
        #expect(Set(try ids(query)) == [6, 10])
    }

    @Test func combinedFiltersAndCount() throws {
        var query = BookQuery()
        query.filter.authorIDs = [try facetID(.author, "Arthur Conan Doyle")]
        query.filter.read = .unread
        #expect(try ids(query) == [10])
        #expect(try store.bookCount(matching: query) == 1)
        query.searchText = "scarlet"
        #expect(try ids(query).isEmpty)
        #expect(try store.bookCount(matching: BookQuery()) == 7)
    }

    // MARK: Search

    @Test func fullTextSearch() throws {
        #expect(try store.search("hound").map(\.id) == [10])
        #expect(try store.search("baskerv").map(\.id) == [10], "prefix match")
        #expect(Set(try store.search("doyle").map(\.id)) == [6, 10], "authors")
        #expect(try store.search("sherlock holmes").count == 2, "series and tags")
        #expect(try store.search("darcy").map(\.id) == [2], "description without HTML")
        #expect(try store.search("espanoles").map(\.id) == [21], "diacritics folded")
        #expect(try store.search("melville").map(\.id) == [20], "search includes archived books")
        #expect(try store.search("   ").isEmpty)
        #expect(try store.search("\"").isEmpty)
        var query = BookQuery(searchText: "austen")
        #expect(Set(try ids(query)) == [2, 3])
        query.searchText = "zzzz"
        #expect(try ids(query).isEmpty)
    }

    @Test func searchFollowsUpdates() throws {
        var emma = Sample.books[1]
        emma.title = "Emma: A Novel of Highbury"
        try store.upsertBooks([emma])
        #expect(try store.search("highbury").map(\.id) == [3])
    }

    // MARK: Facets, recently added, detail

    @Test func facetsWithCounts() throws {
        let authors = try store.facetValues(.author)
        #expect(authors.first { $0.name == "Jane Austen" }?.bookCount == 2)
        #expect(authors.first { $0.name == "Arthur Conan Doyle" }?.bookCount == 2)
        #expect(try store.facetValues(.series).map(\.name) == ["Sherlock Holmes", "Wells Scientific Romances"])
        #expect(try store.facetValues(.format).map(\.name) == ["EPUB", "PDF", "TXT"])
        #expect(try store.facetValues(.language).first { $0.name == "English" }?.bookCount == 6)
        #expect(try store.facetValues(.tag).first { $0.name == "Mystery" }?.bookCount == 2)
    }

    @Test func recentlyAddedGroupsByDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let sections = try store.recentlyAdded(limit: 100, calendar: calendar)
        #expect(sections.count == 7)
        #expect(sections.first?.books.map(\.id) == [32])
        let first = try #require(sections.last)
        #expect(first.books.map(\.id) == [3, 2], "same day, newest first")
        #expect(first.day == calendar.startOfDay(for: Sample.day(0)))
    }

    @Test func missingDetailIsNil() throws {
        #expect(try store.bookDetail(id: 12345) == nil)
    }

    // MARK: Observation

    @Test func observationYieldsCurrentValueThenChanges() async throws {
        var iterator = store.observeTotalBookCount().makeAsyncIterator()
        #expect(try await iterator.next() == 8)
        try store.upsertBooks([BookInput(id: 50, uuid: "u50", title: "Fresh", titleSort: "Fresh", authors: ["A"], authorSort: "A", dateAdded: Sample.day(10))])
        #expect(try await iterator.next() == 9)
    }

    @Test func observedListFollowsQuery() async throws {
        var query = BookQuery()
        query.filter.read = .read
        var iterator = store.observeBooks(matching: query).makeAsyncIterator()
        #expect(try await iterator.next()?.map(\.id) == [6, 2])
        var emma = Sample.books[1]
        emma.isRead = true
        try store.upsertBooks([emma])
        #expect(try await iterator.next()?.map(\.id) == [6, 3, 2])
    }
}
