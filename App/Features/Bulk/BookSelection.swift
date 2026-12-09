import Foundation
import Observation

/// Multi-selection over a book list. Holds ids only, so "Select All" over thousands of books
/// costs nothing (rows are never loaded for it). Order comes from the list (`ordered(in:)`).
@MainActor
@Observable
final class BookSelection {
    private(set) var isActive = false
    private(set) var ids: Set<Int> = []
    /// The last book toggled on (start of "Select Through Here").
    private(set) var anchor: Int?

    var count: Int { ids.count }

    func begin(with id: Int? = nil) {
        isActive = true
        ids = []
        anchor = nil
        if let id { toggle(id) }
    }

    func end() {
        isActive = false
        ids = []
        anchor = nil
    }

    func contains(_ id: Int) -> Bool { ids.contains(id) }

    func toggle(_ id: Int) {
        if ids.contains(id) {
            ids.remove(id)
            if anchor == id { anchor = nil }
        } else {
            ids.insert(id)
            anchor = id
        }
    }

    /// Selects every book in `order` (the list's ids).
    func selectAll(_ order: [Int]) {
        ids = Set(order)
    }

    func clear() {
        ids = []
        anchor = nil
    }

    func isAllSelected(_ order: [Int]) -> Bool { !order.isEmpty && order.allSatisfy(ids.contains) }

    /// Selects every book between the anchor (or the first selected book) and `id`, inclusive.
    func selectRange(to id: Int, in order: [Int]) {
        guard let end = order.firstIndex(of: id) else { return }
        let startID = anchor ?? order.first(where: ids.contains) ?? id
        let start = order.firstIndex(of: startID) ?? end
        for index in min(start, end)...max(start, end) { ids.insert(order[index]) }
        anchor = id
    }

    /// Drops books no longer in the list (e.g. after a filter change).
    func retain(only order: [Int]) {
        let visible = Set(order)
        ids = ids.intersection(visible)
        if let anchor, !visible.contains(anchor) { self.anchor = nil }
    }

    /// The selected books in list order.
    func ordered(in order: [Int]) -> [Int] { order.filter(ids.contains) }
}
