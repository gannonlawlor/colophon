import Foundation
import LibraryStore
import Observation

/// State of a browsable book collection: layout, sort, search (debounced) and filters, composed
/// into one `BookQuery` for the windowed `BookCollectionModel`.
///
/// The Library tab persists its layout and sort; collections opened from elsewhere (an author
/// from a book's detail, a shelf) start from a preset and share the layout preference.
@MainActor
@Observable
final class LibraryViewModel {
    /// Fixed scope that the user's filters add to (a shelf, a magic shelf's books).
    let base: BookFilter
    /// Whether layout and sort are saved (Library tab) or only layout (other collections).
    let persistsSort: Bool

    var layout: BookLayout {
        didSet { preferences.layout = layout }
    }
    var sort: BookSort {
        didSet {
            guard sort != oldValue else { return }
            ascending = sort.defaultAscending
            if persistsSort { preferences.sort = sort }
            update()
        }
    }
    var ascending: Bool {
        didSet {
            if persistsSort { preferences.ascending = ascending }
            update()
        }
    }
    /// What the search field shows. Applied to the query after a pause in typing.
    var searchText = "" {
        didSet {
            guard searchText != oldValue else { return }
            let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            debouncer.submit(trimmed, immediately: trimmed.isEmpty) { [weak self] text in
                self?.appliedSearch = text
            }
        }
    }
    /// The search text the query uses.
    private(set) var appliedSearch = "" {
        didSet { if appliedSearch != oldValue { update() } }
    }
    var filters: FilterSelection {
        didSet { if filters != oldValue { update() } }
    }

    let collection: BookCollectionModel
    /// Selection mode for bulk actions.
    let selection = BookSelection()
    private let preferences: BrowsingPreferences
    private let debouncer: Debouncer<String>

    /// Typing pause before a search runs.
    static let searchDelay: Duration = .milliseconds(250)

    init(
        store: LibraryStore,
        preferences: BrowsingPreferences,
        base: BookFilter = BookFilter(),
        filters: FilterSelection = FilterSelection(),
        persistsSort: Bool = true,
        sleep: @escaping Debouncer<String>.Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.preferences = preferences
        self.base = base
        self.persistsSort = persistsSort
        self.layout = preferences.layout
        let sort: BookSort = persistsSort ? preferences.sort : .dateAdded
        self.sort = sort
        self.ascending = persistsSort ? preferences.ascending : sort.defaultAscending
        self.filters = filters
        self.debouncer = Debouncer(interval: Self.searchDelay, sleep: sleep)
        self.collection = BookCollectionModel(store: store, query: BookQuery())
        update()
    }

    /// The query the current state describes.
    var query: BookQuery {
        BookQuery(sort: sort, ascending: ascending, filter: filters.bookFilter(base: base), searchText: appliedSearch)
    }

    var isSearching: Bool { !appliedSearch.isEmpty }

    var resultCount: Int { collection.count }

    var resultSummary: String {
        let count = collection.count
        return count == 1 ? "1 book" : "\(count.formatted()) books"
    }

    func removeChip(_ chip: FilterChip) {
        filters.remove(chip)
    }

    func clearFilters() {
        filters.clearAll()
    }

    /// Takes the layout saved by another collection screen (it is one preference for all).
    func adoptSavedLayout() {
        let saved = preferences.layout
        if layout != saved { layout = saved }
    }

    /// Clears the search and filters (the "no results" state's button).
    func resetSearchAndFilters() {
        searchText = ""
        filters.clearAll()
    }

    private func update() {
        collection.query = query
    }
}
