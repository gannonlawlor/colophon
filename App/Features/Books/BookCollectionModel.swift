import CWAClient
import Foundation
import LibraryStore
import Observation
import os

/// A windowed view of a book query for lists and grids of any length.
///
/// It observes the *ids* of every matching book in order (cheap even for thousands) and loads
/// full rows only for the pages around what is on screen, keeping a bounded number of pages in
/// memory. Each cell's identity is its book id from the moment the ids arrive, and the collection
/// knows its exact length, so cells can reserve their size before their row is loaded.
///
/// Every change to the library re-runs the id query (off the main thread, in GRDB's observation)
/// and reloads the resident pages, so edits and syncs show up in place.
@MainActor
@Observable
final class BookCollectionModel {
    /// Rows per page loaded from the store.
    static let pageSize = 60
    /// Pages kept in memory (the most recently shown ones).
    static let residentPages = 6

    private(set) var ids: [Int] = []
    /// Loaded rows of the resident pages, by book id.
    private(set) var rows: [Int: BookListItem] = [:]
    /// False until the first ids for the current query arrived.
    private(set) var hasLoaded = false
    private(set) var error: String?

    /// What to show. Changing it restarts the observation in `run()`; the old ids stay visible
    /// until the new ones arrive, so nothing flashes empty.
    var query: BookQuery {
        didSet { if query != oldValue { generation += 1 } }
    }
    /// Incremented per query change; `run()` is keyed on it.
    private(set) var generation = 0

    private let store: LibraryStore
    private var indexByID: [Int: Int] = [:]
    /// Resident page numbers, most recently used last.
    private var pages: [Int] = []
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "BookCollection")

    init(store: LibraryStore, query: BookQuery) {
        self.store = store
        self.query = query
    }

    var count: Int { ids.count }

    func item(for id: Int) -> BookListItem? { rows[id] }

    /// Follows the current query until cancelled. Call from `.task(id: model.generation)`.
    func run() async {
        let query = self.query
        do {
            for try await ids in store.observeBookIDs(matching: query) {
                guard query == self.query else { return }
                apply(ids)
            }
        } catch is CancellationError {
        } catch {
            logger.error("Book list observation failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            self.error = error.localizedDescription
        }
    }

    /// Installs a new id list and reloads the resident pages (or the first page).
    func apply(_ newIDs: [Int]) {
        let changedOrder = newIDs != ids
        // Assigning equal ids would still invalidate every view that reads them, and a `List`
        // then walks all of them again (seconds at 20,000 books): only a real change is stored.
        if changedOrder {
            ids = newIDs
            indexByID = Dictionary(newIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        }
        if !hasLoaded { hasLoaded = true }
        if error != nil { error = nil }
        let lastPage = max(0, (newIDs.count - 1) / Self.pageSize)
        var keep = pages.filter { $0 <= lastPage }
        if keep.isEmpty { keep = [0] }
        pages = []
        rows = [:]
        for page in keep { load(page: page) }
    }

    /// A cell for `id` is about to show: makes sure its page and the neighbouring ones are loaded.
    func willShow(_ id: Int) {
        guard let index = indexByID[id] else { return }
        let page = index / Self.pageSize
        for neighbour in [page, page + 1, page - 1] where neighbour >= 0 && neighbour * Self.pageSize < ids.count {
            if let position = pages.firstIndex(of: neighbour) {
                if neighbour == page {
                    pages.remove(at: position)
                    pages.append(page)
                }
            } else {
                load(page: neighbour)
            }
        }
    }

    private func load(page: Int) {
        let start = page * Self.pageSize
        guard start < ids.count else { return }
        let slice = Array(ids[start..<min(start + Self.pageSize, ids.count)])
        do {
            for row in try store.books(ids: slice) { rows[row.id] = row }
        } catch {
            logger.error("Could not load rows: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            return
        }
        pages.append(page)
        while pages.count > Self.residentPages {
            let evicted = pages.removeFirst()
            let evictStart = evicted * Self.pageSize
            for id in ids[evictStart..<min(evictStart + Self.pageSize, ids.count)] { rows[id] = nil }
        }
    }

    /// Resident page numbers (tests).
    var residentPageNumbers: [Int] { pages }
}
