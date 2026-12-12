import Foundation
import GRDB

/// Live queries for SwiftUI: each method returns a stream that yields the current value
/// immediately and again after every committed change that affects it (GRDB `ValueObservation`).
/// Iterate it from a `.task` modifier or a view model; cancelling the task stops observation.
extension LibraryStore {
    /// Books matching `query` (first `limit` rows).
    public func observeBooks(matching query: BookQuery, limit: Int = 500) -> AsyncThrowingStream<[BookListItem], any Error> {
        observe { db in try Self.books(db, query: query, limit: limit, offset: 0) }
    }

    /// Number of books matching `query`.
    public func observeBookCount(matching query: BookQuery) -> AsyncThrowingStream<Int, any Error> {
        observe { db in try Self.bookCount(db, query: query) }
    }

    /// Number of stored books, archived included.
    public func observeTotalBookCount() -> AsyncThrowingStream<Int, any Error> {
        observe(Self.totalBookCount)
    }

    /// One book's detail (`nil` once it is deleted).
    public func observeBookDetail(id: Int) -> AsyncThrowingStream<BookDetail?, any Error> {
        observe { db in try Self.bookDetail(db, id: id) }
    }

    /// Recently added books grouped by day.
    public func observeRecentlyAdded(limit: Int = 200, calendar: Calendar = .current) -> AsyncThrowingStream<[RecentlyAddedSection], any Error> {
        observe { db in try Self.recentlyAdded(db, limit: limit, calendar: calendar) }
    }

    /// Values of a filter facet with counts.
    public func observeFacetValues(_ kind: FacetKind) -> AsyncThrowingStream<[FacetValue], any Error> {
        observe { db in try Self.facetValues(db, kind: kind) }
    }

    /// Stored shelves with counts.
    public func observeShelves() -> AsyncThrowingStream<[ShelfSummary], any Error> {
        observe(Self.shelves)
    }

    /// Book ids on the user's private Favorites shelf.
    public func observeFavoriteBookIDs() -> AsyncThrowingStream<Set<Int>, any Error> {
        observe(Self.favoriteBookIDs)
    }

    /// Generic observation; wraps GRDB's `AsyncValueObservation` so callers need not import GRDB.
    func observe<T: Sendable>(_ fetch: @escaping @Sendable (Database) throws -> T) -> AsyncThrowingStream<T, any Error> {
        let observation = ValueObservation.tracking(fetch)
        let values = observation.values(in: writer)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in values {
                        continuation.yield(value)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
