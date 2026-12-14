import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import Colophon

/// A small library for view-model tests.
enum Library {
    static let base = Date(timeIntervalSince1970: 1_796_000_000)

    static func store() throws -> LibraryStore {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks([
            BookInput(id: 1, uuid: "u1", title: "Emma", titleSort: "Emma", authors: ["Jane Austen"], authorSort: "Austen, Jane",
                      tags: ["Love stories"], languages: ["English"], dateAdded: base),
            BookInput(id: 2, uuid: "u2", title: "Pride and Prejudice", titleSort: "Pride and Prejudice", authors: ["Jane Austen"],
                      authorSort: "Austen, Jane", tags: ["Love stories", "England"], languages: ["English"],
                      comments: "<p>Darcy</p>", dateAdded: base.addingTimeInterval(60), isRead: true),
            BookInput(id: 3, uuid: "u3", title: "A Study in Scarlet", titleSort: "Study in Scarlet, A", authors: ["Arthur Conan Doyle"],
                      authorSort: "Doyle, Arthur Conan", series: "Sherlock Holmes", seriesIndex: 1, tags: ["Mystery"],
                      languages: ["English"], dateAdded: base.addingTimeInterval(120)),
            BookInput(id: 4, uuid: "u4", title: "The Hound of the Baskervilles", titleSort: "Hound of the Baskervilles, The",
                      authors: ["Arthur Conan Doyle"], authorSort: "Doyle, Arthur Conan", series: "Sherlock Holmes", seriesIndex: 5,
                      tags: ["Mystery"], languages: ["English"], dateAdded: base.addingTimeInterval(180)),
            BookInput(id: 5, uuid: "u5", title: "Don Quijote", titleSort: "Don Quijote", authors: ["Miguel de Cervantes"],
                      authorSort: "Cervantes, Miguel de", tags: ["Españoles"], languages: ["Spanish"], dateAdded: base.addingTimeInterval(240)),
            BookInput(id: 6, uuid: "u6", title: "Moby Dick", titleSort: "Moby Dick", authors: ["Herman Melville"],
                      authorSort: "Melville, Herman", languages: ["English"], dateAdded: base.addingTimeInterval(300), isArchived: true),
        ])
        return store
    }

    static func facet(_ store: LibraryStore, _ kind: FacetKind, _ name: String) throws -> FilterValue {
        FilterValue(try #require(try store.facetValues(kind).first { $0.name == name }))
    }
}

@MainActor
@Suite("library view model: sort, search, filters")
struct LibraryViewModelTests {
    let store: LibraryStore
    let defaults = freshDefaults()
    let sleeper = ManualSleeper()

    init() throws {
        store = try Library.store()
    }

    func makeModel(persistsSort: Bool = true) -> LibraryViewModel {
        let sleeper = self.sleeper
        return LibraryViewModel(store: store, preferences: BrowsingPreferences(defaults: defaults),
                                persistsSort: persistsSort, sleep: { try await sleeper.sleep($0) })
    }

    @Test func defaultsAreNewestFirstGrid() {
        let model = makeModel()
        #expect(model.layout == .grid)
        #expect(model.query == BookQuery(sort: .dateAdded, ascending: false))
        #expect(model.query.filter.archived == .hide)
    }

    @Test func layoutAndSortAreRemembered() {
        let model = makeModel()
        model.layout = .list
        model.sort = .title
        #expect(model.ascending, "a new sort starts in its natural direction")
        model.ascending = false
        let relaunched = makeModel()
        #expect(relaunched.layout == .list)
        #expect(relaunched.sort == .title)
        #expect(relaunched.ascending == false)
    }

    @Test func presetCollectionsDoNotOverwriteTheLibrarySort() {
        let library = makeModel()
        library.sort = .author
        let preset = makeModel(persistsSort: false)
        #expect(preset.sort == .dateAdded)
        preset.sort = .series
        #expect(makeModel().sort == .author)
        preset.layout = .list
        #expect(makeModel().layout == .list, "the layout is shared")
    }

    @Test func sortChangesTheCollectionOrder() async {
        let model = makeModel()
        model.sort = .title
        let task = Task { await model.collection.run() }
        defer { task.cancel() }
        await waitUntil { model.collection.ids == [5, 1, 4, 2, 3] }
        #expect(model.collection.ids == [5, 1, 4, 2, 3], "title sort uses calibre's sort title; archived hidden")
    }

    @Test func searchIsDebounced() async {
        let model = makeModel()
        model.searchText = "s"
        model.searchText = "sh"
        model.searchText = "sherlock"
        await waitUntil { sleeper.pendingCount == 1 }
        #expect(model.query.searchText == "", "nothing applied while typing")
        #expect(sleeper.requested.allSatisfy { $0 == LibraryViewModel.searchDelay })
        sleeper.advance()
        await waitUntil { model.query.searchText == "sherlock" }
        #expect(model.isSearching)
    }

    @Test func clearingTheSearchAppliesAtOnce() async {
        let model = makeModel()
        model.searchText = "emma"
        await waitUntil { sleeper.pendingCount == 1 }
        sleeper.advance()
        await waitUntil { model.query.searchText == "emma" }
        model.searchText = "   "
        #expect(model.query.searchText == "", "empty search needs no debounce")
        #expect(sleeper.pendingCount == 0)
    }

    @Test func filtersSearchAndSortCompose() async throws {
        let model = makeModel()
        model.sort = .series
        model.filters.toggle(.author, try Library.facet(store, .author, "Arthur Conan Doyle"))
        model.filters.read = .unread
        model.searchText = "baskerv"
        await waitUntil { sleeper.pendingCount == 1 }
        sleeper.advance()
        await waitUntil { model.query.searchText == "baskerv" }
        let query = model.query
        #expect(query.sort == .series)
        #expect(query.filter.authorIDs.count == 1)
        #expect(query.filter.read == .unread)
        #expect(try store.bookIDs(matching: query) == [4])
    }

    @Test func chipsAndClearAll() throws {
        let model = makeModel()
        let austen = try Library.facet(store, .author, "Jane Austen")
        let mystery = try Library.facet(store, .tag, "Mystery")
        model.filters.toggle(.author, austen)
        model.filters.toggle(.tag, mystery)
        model.filters.read = .read
        model.filters.archived = .include
        #expect(model.filters.chips.map(\.label) == ["Jane Austen", "Mystery", "Read", "Including archived"])
        #expect(model.filters.activeCount == 4)
        model.removeChip(model.filters.chips[0])
        #expect(model.filters.values(for: .author).isEmpty)
        #expect(model.query.filter.authorIDs.isEmpty)
        model.clearFilters()
        #expect(model.filters.isEmpty)
        #expect(model.query.filter.archived == .hide, "clear all hides archived books again")
    }

    @Test func baseScopeStaysUnderUserFilters() throws {
        var base = BookFilter()
        base.bookIDs = [1, 2, 3]
        let model = LibraryViewModel(store: store, preferences: BrowsingPreferences(defaults: defaults), base: base, persistsSort: false)
        model.filters.toggle(.author, try Library.facet(store, .author, "Jane Austen"))
        #expect(Set(try store.bookIDs(matching: model.query)) == [1, 2])
        model.clearFilters()
        #expect(model.query.filter.bookIDs == [1, 2, 3])
    }
}

@MainActor
@Suite("filter selection")
struct FilterSelectionTests {
    @Test func toggleAndFormatsByName() {
        var selection = FilterSelection()
        let epub = FilterValue(valueID: nil, name: "epub")
        selection.toggle(.format, epub)
        #expect(selection.bookFilter().formats == ["EPUB"])
        selection.toggle(.format, epub)
        #expect(selection.isEmpty)
    }

    @Test func presetForASeriesIncludesArchived() {
        let preset = CollectionPreset.value(.series, NamedValue(id: 7, name: "Sherlock Holmes"))
        #expect(preset.title == "Sherlock Holmes")
        #expect(preset.filters.bookFilter().seriesIDs == [7])
        #expect(preset.filters.archived == .include)
        let author = CollectionPreset.value(.author, NamedValue(id: 3, name: "Jane Austen"))
        #expect(author.filters.archived == .hide)
    }
}

@MainActor
@Suite("debouncer")
struct DebouncerTests {
    @Test func onlyTheLastValueRuns() async {
        let sleeper = ManualSleeper()
        let debouncer = Debouncer<String>(interval: .milliseconds(300)) { try await sleeper.sleep($0) }
        var applied: [String] = []
        for text in ["a", "ab", "abc"] {
            debouncer.submit(text) { applied.append($0) }
        }
        await waitUntil { sleeper.pendingCount == 1 }
        sleeper.advance()
        await debouncer.pendingTask?.value
        #expect(applied == ["abc"])
    }

    @Test func immediateCancelsPending() async {
        let sleeper = ManualSleeper()
        let debouncer = Debouncer<String>(interval: .milliseconds(300)) { try await sleeper.sleep($0) }
        var applied: [String] = []
        debouncer.submit("slow") { applied.append($0) }
        debouncer.submit("", immediately: true) { applied.append($0) }
        await waitUntil { sleeper.pendingCount == 0 }
        sleeper.advance()
        #expect(applied == [""])
    }
}

@MainActor
@Suite("windowed collection")
struct BookCollectionModelTests {
    @Test func loadsPagesAroundWhatIsShownAndEvicts() throws {
        let store = try LibraryStore.inMemory()
        try store.addSyntheticBooks(count: 1_000)
        let model = BookCollectionModel(store: store, query: BookQuery(sort: .title, ascending: true))
        let ids = try store.bookIDs(matching: model.query)
        model.apply(ids)
        #expect(model.count == ids.count)
        #expect(model.residentPageNumbers == [0])
        #expect(model.item(for: ids[0]) != nil)
        #expect(model.item(for: ids[BookCollectionModel.pageSize]) == nil, "only the first page is loaded")

        model.willShow(ids[5 * BookCollectionModel.pageSize])
        #expect(Set(model.residentPageNumbers).isSuperset(of: [4, 5, 6]))
        #expect(model.item(for: ids[5 * BookCollectionModel.pageSize + 3])?.id == ids[5 * BookCollectionModel.pageSize + 3])

        for page in stride(from: 6, to: 15, by: 1) {
            model.willShow(ids[page * BookCollectionModel.pageSize])
        }
        #expect(model.residentPageNumbers.count <= BookCollectionModel.residentPages)
        #expect(model.rows.count <= BookCollectionModel.residentPages * BookCollectionModel.pageSize)
        #expect(model.item(for: ids[0]) == nil, "old pages are evicted")
    }

    @Test func changesReloadResidentRowsInPlace() async throws {
        let store = try Library.store()
        let model = BookCollectionModel(store: store, query: BookQuery())
        let task = Task { await model.run() }
        defer { task.cancel() }
        await waitUntil { model.hasLoaded }
        #expect(model.item(for: 1)?.title == "Emma")
        try store.upsertBooks([BookInput(id: 1, uuid: "u1", title: "Emma (revised)", titleSort: "Emma", authors: ["Jane Austen"],
                                         authorSort: "Austen, Jane", dateAdded: Library.base)])
        await waitUntil { model.item(for: 1)?.title == "Emma (revised)" }
    }

    @Test func queryChangeKeepsOldIDsUntilNewOnesArrive() {
        let model = BookCollectionModel(store: try! Library.store(), query: BookQuery())
        model.apply([1, 2])
        let generation = model.generation
        model.query = BookQuery(sort: .title, ascending: true)
        #expect(model.generation == generation + 1)
        #expect(model.ids == [1, 2])
        model.query = BookQuery(sort: .title, ascending: true)
        #expect(model.generation == generation + 1, "the same query does not restart")
    }
}

@MainActor
@Suite("facet picker")
struct FacetPickerTests {
    @Test func searchIgnoresCaseAndDiacritics() async throws {
        let store = try Library.store()
        let model = FacetPickerModel(facet: .tag, store: store)
        await model.load()
        #expect(model.values.map(\.name).contains("Españoles"))
        model.searchText = "espan"
        #expect(model.filtered.map(\.name) == ["Españoles"])
        model.searchText = "LOVE"
        #expect(model.filtered.first?.bookCount == 2)
        model.searchText = "st"
        #expect(Set(model.filtered.map(\.name)) == ["Love stories", "Mystery"])
    }

    @Test func chosenValuesComeFirst() {
        let values = [FacetValue(valueID: 1, name: "A", bookCount: 1), FacetValue(valueID: 2, name: "B", bookCount: 1)]
        #expect(FacetPickerModel.ordered(values, selected: [FilterValue(valueID: 2, name: "B")]).map(\.name) == ["B", "A"])
    }
}

@Suite("missing metadata rules")
struct MissingMetadataTests {
    @Test func gaps() {
        let complete = MetadataFacts(hasCover: true, hasDescription: true, tagCount: 2, hasSeries: true, identifierCount: 1, identifiersLoaded: true)
        #expect(MetadataGap.gaps(for: complete).isEmpty)
        let bare = MetadataFacts(hasCover: false, hasDescription: false, tagCount: 0, hasSeries: false, identifierCount: 0, identifiersLoaded: true)
        #expect(MetadataGap.gaps(for: bare) == [.cover, .description, .tags, .series, .identifiers])
        let unknownIdentifiers = MetadataFacts(hasCover: true, hasDescription: true, tagCount: 1, hasSeries: false, identifierCount: 0, identifiersLoaded: false)
        #expect(MetadataGap.gaps(for: unknownIdentifiers) == [.series], "identifiers that were never loaded are not reported missing")
        #expect(MetadataGap.accessibilityDescription([.cover, .tags]) == "Missing cover and tags")
        #expect(MetadataGap.accessibilityDescription([]) == nil)
    }
}

@MainActor
@Suite("recently added")
struct RecentlyAddedTests {
    @Test func visitsMarkNewBooksAndResetTheBadge() {
        let defaults = freshDefaults()
        var clock = Date(timeIntervalSince1970: 1_000)
        let visits = RecentlyAddedVisits(preferences: BrowsingPreferences(defaults: defaults), now: { clock })
        #expect(visits.lastVisit == Date(timeIntervalSince1970: 1_000), "first run starts the clock")
        let old = BookListItem(id: 1, title: "Old", authors: "A", dateAdded: Date(timeIntervalSince1970: 500))
        let fresh = BookListItem(id: 2, title: "Fresh", authors: "A", dateAdded: Date(timeIntervalSince1970: 1_500))
        #expect(!visits.isNew(fresh), "nothing is marked before a visit")
        clock = Date(timeIntervalSince1970: 2_000)
        visits.beginVisit()
        #expect(visits.isNew(fresh))
        #expect(!visits.isNew(old))
        #expect(visits.lastVisit == Date(timeIntervalSince1970: 2_000))
        let relaunched = RecentlyAddedVisits(preferences: BrowsingPreferences(defaults: defaults), now: { clock })
        #expect(relaunched.lastVisit == Date(timeIntervalSince1970: 2_000))
    }

    @Test func dayHeaders() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_US")
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 15)))
        func day(_ offset: Int) -> Date { calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: now)!) }
        #expect(RecentlyAddedViewModel.header(for: day(0), now: now, calendar: calendar) == "Today")
        #expect(RecentlyAddedViewModel.header(for: day(-1), now: now, calendar: calendar) == "Yesterday")
        #expect(RecentlyAddedViewModel.header(for: day(-3), now: now, calendar: calendar) == "Sunday")
        #expect(RecentlyAddedViewModel.header(for: day(-20), now: now, calendar: calendar).contains("November"))
        #expect(RecentlyAddedViewModel.header(for: day(-400), now: now, calendar: calendar).contains("2025"))
    }

    @Test func growsInSteps() async throws {
        let store = try LibraryStore.inMemory()
        try store.addSyntheticBooks(count: 400)
        let model = RecentlyAddedViewModel(store: store)
        let task = Task { await model.run() }
        await waitUntil { model.hasLoaded }
        task.cancel()
        #expect(model.bookCount == RecentlyAddedViewModel.step)
        model.didReachEnd()
        #expect(model.limit == RecentlyAddedViewModel.step * 2)
    }

    @Test func attentionCardStartsCollapsedAndPersists() {
        let defaults = freshDefaults()
        let prefs = BrowsingPreferences(defaults: defaults)
        #expect(!prefs.isRecentlyAddedAttentionExpanded)
        prefs.isRecentlyAddedAttentionExpanded = true
        #expect(BrowsingPreferences(defaults: defaults).isRecentlyAddedAttentionExpanded)
        prefs.resetForSignOut()
        #expect(prefs.isRecentlyAddedAttentionExpanded, "UI collapse state stays across sign-out")
    }
}

@Suite("description rendering")
struct DescriptionRendererTests {
    func text(_ html: String) -> String {
        String(DescriptionRenderer.render(html).characters)
    }

    /// The 300 KB description of test-server/shapes.py ("Library shapes"): cut to the cap, still
    /// paragraphs, and quick enough to render when the detail screen opens.
    @Test func aHugeDescriptionIsCutAndStaysQuick() {
        let html = "<p>" + (0..<640).map { index in
            "Paragraph \(index): " + String(repeating: "A long description of nothing in particular. ", count: 10)
        }.joined(separator: "</p><p>") + "</p>"
        #expect(html.count > 290_000)
        let start = Date()
        let rendered = DescriptionRenderer.render(html)
        let seconds = Date().timeIntervalSince(start)
        let text = String(rendered.characters)
        #expect(text.count < DescriptionRenderer.maximumInputLength)
        #expect(text.hasPrefix("Paragraph 0: A long description"))
        #expect(text.contains("\n\nParagraph 1: "))
        print("DescriptionRenderer: \(html.count) characters in, \(text.count) out, \(String(format: "%.3f", seconds)) s")
        #expect(seconds < 5)
    }

    @Test func paragraphsAndInlineStyles() {
        let rendered = DescriptionRenderer.render("<p>Elizabeth and Mr <b>Darcy</b>.</p><p>Second <i>paragraph</i>.</p>")
        #expect(String(rendered.characters) == "Elizabeth and Mr Darcy.\n\nSecond paragraph.")
        let bold = rendered.runs.first { String(rendered[$0.range].characters) == "Darcy" }
        #expect(bold?.inlinePresentationIntent == .stronglyEmphasized)
        let italic = rendered.runs.first { String(rendered[$0.range].characters) == "paragraph" }
        #expect(italic?.inlinePresentationIntent == .emphasized)
    }

    @Test func listsHeadingsAndBreaks() {
        #expect(text("<h2>Contents</h2><ul><li>One</li><li>Two</li></ul>") == "Contents\n\n• One\n• Two")
        #expect(text("<ol><li>First</li><li>Second</li></ol>") == "1. First\n2. Second")
        #expect(text("Line one<br>Line two") == "Line one\nLine two")
        #expect(text("  lots   of\n\n spaces  ") == "lots of\n\nspaces", "plain text keeps paragraphs")
        #expect(text("<p>  lots   of\n spaces </p>") == "lots of spaces")
        #expect(text("Fish &amp; chips &lt;3") == "Fish & chips <3")
    }

    @Test func scriptsStylesAndEmbedsAreDropped() {
        let hostile = """
        <p>Safe</p><script>alert('x')</script><style>p{color:red}</style>
        <iframe src="https://evil.example/frame"></iframe><object data="x.swf">fallback</object>
        <svg><text>vector</text></svg><noscript>no</noscript>
        """
        #expect(text(hostile) == "Safe")
    }

    @Test func remoteImagesAreNeverReferenced() {
        let rendered = DescriptionRenderer.render(#"<p>Cover <img src="https://tracker.example/pixel.gif" onerror="alert(1)"> here</p>"#)
        #expect(String(rendered.characters) == "Cover here")
        #expect(rendered.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
    }

    @Test func onlyHTTPLinksSurvive() {
        let rendered = DescriptionRenderer.render(#"""
        <a href="javascript:alert(1)">js</a> <a href="data:text/html,x">data</a> <a href="file:///etc/passwd">file</a>
        <a href="/relative">rel</a> <a href="https://example.org/book" onclick="steal()">web</a>
        """#)
        #expect(String(rendered.characters) == "js data file rel web")
        let links = rendered.runs.compactMap(\.link)
        #expect(links == [URL(string: "https://example.org/book")!])
    }

    @Test func escapedMarkupStaysVisibleText() {
        // CWA stores disallowed tags escaped (API_NOTES §5.4); they must show as text, not run.
        #expect(text("<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>") == "<script>alert(1)</script>")
    }

    @Test func malformedAndDeepInputIsHandled() {
        #expect(text("<p>Unclosed <b>bold <i>both") == "Unclosed bold both")
        let deep = String(repeating: "<span>", count: 5_000) + "deep" + String(repeating: "</span>", count: 5_000)
        #expect(text(deep) == "deep", "pathological nesting never shows raw markup")
        #expect(DescriptionRenderer.strippingTags("<b>a</b><script>x()</script>&lt;b&gt;") .split(separator: " ").joined(separator: " ") == "a <b>")
        let huge = String(repeating: "<p>word</p>", count: 40_000)
        #expect(text(huge).count <= DescriptionRenderer.maximumInputLength)
        #expect(text("").isEmpty)
    }
}

@Suite("identifier links")
struct IdentifierLinkTests {
    @Test func knownSchemes() {
        #expect(IdentifierLinks.url(type: "isbn", value: "978-0-14-143951-8")?.absoluteString == "https://www.worldcat.org/isbn/9780141439518")
        #expect(IdentifierLinks.url(type: "isbn", value: "12345") == nil, "not an ISBN")
        #expect(IdentifierLinks.url(type: "goodreads", value: "1885")?.absoluteString == "https://www.goodreads.com/book/show/1885")
        #expect(IdentifierLinks.url(type: "amazon", value: "B000FC1PJI")?.absoluteString == "https://www.amazon.com/dp/B000FC1PJI")
        #expect(IdentifierLinks.url(type: "google", value: "abc/../x")?.absoluteString.contains("/../") == false)
        #expect(IdentifierLinks.url(type: "uri", value: "javascript:alert(1)") == nil)
        #expect(IdentifierLinks.url(type: "uri", value: "https://example.org")?.host() == "example.org")
        #expect(IdentifierLinks.url(type: "mystery", value: "x") == nil)
        #expect(IdentifierLinks.displayName("isbn") == "ISBN")
        #expect(IdentifierLinks.displayName("custom") == "Custom")
    }
}

@MainActor
@Suite("covers and formatting")
struct CoverAndTextTests {
    @Test func cacheKeyVersionsByModification() {
        let a = CoverLoader.cacheKey(host: "h", bookID: 2, resolution: .medium, lastModified: nil)
        let b = CoverLoader.cacheKey(host: "h", bookID: 2, resolution: .medium, lastModified: Date(timeIntervalSince1970: 100))
        #expect(a == "cover/h/2/md/0")
        #expect(a != b)
        #expect(a != CoverLoader.cacheKey(host: "other", bookID: 2, resolution: .medium, lastModified: nil))
    }

    @Test func placeholderIsStable() {
        #expect(CoverPlaceholder.hue(for: "Emma") == CoverPlaceholder.hue(for: "Emma"))
        #expect((0..<1).contains(CoverPlaceholder.hue(for: "Emma")))
        #expect(CoverPlaceholder.initials("The Hound of the Baskervilles") == "HB")
        #expect(CoverPlaceholder.initials("Emma") == "E")
        #expect(CoverPlaceholder.initials("1984") == "1")
    }

    @Test func seriesAndAccessibilityText() {
        #expect(BookText.seriesPosition(5) == "5")
        #expect(BookText.seriesPosition(1.5) == "1.5")
        #expect(BookText.series("Holmes", 2) == "Holmes #2")
        #expect(BookText.series(nil, 2) == nil)
        let item = BookListItem(id: 1, title: "Hound", authors: "Doyle", seriesName: "Holmes", seriesIndex: 5, isRead: true, isArchived: true)
        #expect(BookText.accessibilityLabel(item) == "Hound, by Doyle, Holmes, book 5, read, archived")
    }

    @Test func syncStatusText() {
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(SyncStatusLine.idleText(lastSync: nil, now: now) == "Not synced yet")
        #expect(SyncStatusLine.idleText(lastSync: now.addingTimeInterval(-10), now: now) == "Updated just now")
        #expect(SyncStatusLine.idleText(lastSync: now.addingTimeInterval(-600), now: now).hasPrefix("Updated"))
    }

    @Test func recentSearchesDeduplicateCapAndClearOnSignOut() {
        let suite = "colophon.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = BrowsingPreferences(defaults: defaults)

        prefs.recordSearch("   ")
        #expect(prefs.recentSearches.isEmpty)

        prefs.recordSearch("Holmes")
        prefs.recordSearch("Austen")
        prefs.recordSearch("holmes") // case-insensitive move to front
        #expect(prefs.recentSearches == ["holmes", "Austen"])

        for i in 1...8 {
            prefs.recordSearch("Query \(i)")
        }
        #expect(prefs.recentSearches.count == BrowsingPreferences.maxRecentSearches)
        #expect(prefs.recentSearches.first == "Query 8")

        prefs.removeRecentSearch("Query 8")
        #expect(prefs.recentSearches.first == "Query 7")

        prefs.resetForSignOut()
        #expect(prefs.recentSearches.isEmpty)
    }
}

/// Records calls from the detail screen's network actions.
final class ActionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

@MainActor
@Suite("book detail")
struct BookDetailViewModelTests {
    let store: LibraryStore

    init() throws {
        store = try Library.store()
        try store.applyEnrichment([EnrichmentInput(bookID: 4, source: .opds, pubdate: nil, formats: [
            FormatInput(format: "pdf", size: 2_000, modified: nil),
            FormatInput(format: "azw3", size: 1_000, modified: nil),
            FormatInput(format: "epub", size: 3_000, modified: nil),
        ])])
    }

    func actions(log: ActionLog, failDetails: Bool = false, download: (@Sendable (DownloadProgressHandler) async throws -> URL)? = nil) -> BookDetailActions {
        BookDetailActions(
            refreshDetails: { id, uuid in
                log.add("details \(id) \(uuid)")
                if failDetails { throw URLError(.notConnectedToInternet) }
            },
            loadIdentifiers: { id in log.add("identifiers \(id)") },
            download: { _, _, _, progress in
                if let download { return try await download(progress) }
                return URL(fileURLWithPath: "/tmp/x/book.epub")
            }
        )
    }

    func loadedModel(_ actions: BookDetailActions?, canEdit: Bool? = true) throws -> BookDetailViewModel {
        let model = BookDetailViewModel(bookID: 4, store: store, actions: actions, canEdit: canEdit)
        model.apply(try store.bookDetail(id: 4))
        return model
    }

    @Test func showsLocalDataWithSeriesAndRenderedDescription() throws {
        let model = try loadedModel(nil)
        #expect(model.detail?.item.title == "The Hound of the Baskervilles")
        #expect(model.seriesBooks.map(\.id) == [3, 4], "series in reading order")
        #expect(model.description == nil, "no description stored")
        let other = BookDetailViewModel(bookID: 2, store: store, actions: nil, canEdit: nil)
        other.apply(try store.bookDetail(id: 2))
        #expect(other.description.map { String($0.characters) } == "Darcy")
        #expect(other.seriesBooks.isEmpty)
    }

    @Test func formatsPutEPUBFirst() throws {
        #expect(try loadedModel(nil).downloadFormats.map(\.format) == ["EPUB", "AZW3", "PDF"])
    }

    @Test func refreshLoadsDetailsAndIdentifiersForEditors() async throws {
        let log = ActionLog()
        let model = try loadedModel(actions(log: log))
        await model.refresh()
        #expect(model.refreshState == .done)
        #expect(Set(log.all) == ["details 4 u4", "identifiers 4"])
    }

    @Test func viewersDoNotAskForIdentifiers() async throws {
        let log = ActionLog()
        let model = try loadedModel(actions(log: log), canEdit: false)
        #expect(!model.canLoadIdentifiers)
        await model.refresh()
        #expect(log.all == ["details 4 u4"])
    }

    @Test func refreshFailureKeepsLocalData() async throws {
        let model = try loadedModel(actions(log: ActionLog(), failDetails: true))
        await model.refresh()
        guard case .failed(let message) = model.refreshState else {
            Issue.record("expected a failure, got \(model.refreshState)")
            return
        }
        #expect(message.hasPrefix("Couldn’t refresh from the server."))
        #expect(message.hasSuffix("Showing saved details."))
        #expect(model.detail?.item.title == "The Hound of the Baskervilles")
    }

    @Test func downloadReportsProgressThenReady() async throws {
        let gate = ManualSleeper()
        let file = URL(fileURLWithPath: "/tmp/colophon-test/book.epub")
        let model = try loadedModel(actions(log: ActionLog()) { progress in
            progress(50, 100)
            try await gate.sleep(.zero)
            return file
        })
        model.startDownload(format: "EPUB")
        #expect(model.isDownloading)
        await waitUntil { model.download == .downloading(format: "EPUB", fraction: 0.5) }
        model.startDownload(format: "PDF")
        #expect(model.download == .downloading(format: "EPUB", fraction: 0.5), "one download at a time")
        await waitUntil { gate.pendingCount == 1 }
        gate.advance()
        await waitUntil { model.download == .ready(file) }
    }

    @Test func downloadFailureAndCancel() async throws {
        let failing = try loadedModel(actions(log: ActionLog()) { _ in throw CWAError.forbidden })
        failing.startDownload(format: "EPUB")
        await waitUntil { if case .failed = failing.download { true } else { false } }
        failing.dismissDownloadError()
        #expect(failing.download == .idle)

        let gate = ManualSleeper()
        let slow = try loadedModel(actions(log: ActionLog()) { _ in
            try await gate.sleep(.seconds(60))
            return URL(fileURLWithPath: "/tmp/never")
        })
        slow.startDownload(format: "EPUB")
        await waitUntil { gate.pendingCount == 1 }
        slow.cancelDownload()
        #expect(slow.download == .idle)
    }
}

@MainActor
@Suite("magic shelves")
struct MagicShelfModelTests {
    let shelf = ShelfSummary(id: 1, serverID: 9, kind: .magic, name: "Unread", isPublic: false, icon: nil, bookCount: 0)

    @Test func loadsIDsFromTheServer() async {
        let model = MagicShelfModel(shelf: shelf) { [3, 4, 3] }
        #expect(model.state == .loading)
        await model.load()
        #expect(model.state == .loaded([3, 4]))
    }

    @Test func offlineSaysWhyInsteadOfShowingNothing() async {
        let model = MagicShelfModel(shelf: shelf) { throw URLError(.notConnectedToInternet) }
        await model.load()
        guard case .failed(let message) = model.state else {
            Issue.record("expected a failure, got \(model.state)")
            return
        }
        #expect(!message.isEmpty)
    }
}

@Suite("book grid metrics")
struct BookGridMetricsTests {
    @Test func phoneWidthsUseThreeColumns() {
        #expect(BookGridMetrics.columnCount(containerWidth: 375, minimumCellWidth: 104) == 3)
        #expect(BookGridMetrics.cellWidth(containerWidth: 375, minimumCellWidth: 104) == 105)

        #expect(BookGridMetrics.columnCount(containerWidth: 402, minimumCellWidth: 104) == 3)
        #expect(BookGridMetrics.cellWidth(containerWidth: 402, minimumCellWidth: 104) == 114)
    }

    @Test func beforeFirstLayoutFallsBackToMinimumWidth() {
        #expect(BookGridMetrics.columnCount(containerWidth: 0, minimumCellWidth: 104) == 0)
        #expect(BookGridMetrics.cellWidth(containerWidth: 0, minimumCellWidth: 104) == 104)
    }

    @Test func largerDynamicTypeReducesColumnCount() {
        #expect(BookGridMetrics.columnCount(containerWidth: 402, minimumCellWidth: 140) == 2)
        #expect(BookGridMetrics.cellWidth(containerWidth: 402, minimumCellWidth: 140) == 178)
    }
}
