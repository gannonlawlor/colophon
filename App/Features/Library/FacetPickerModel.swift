import Foundation
import LibraryStore
import Observation

/// Values of one facet with counts, searchable (authors and tags can number in the thousands).
@MainActor
@Observable
final class FacetPickerModel {
    let facet: FilterFacet
    private(set) var values: [FacetValue] = []
    private(set) var hasLoaded = false
    var searchText = ""

    private let store: LibraryStore

    init(facet: FilterFacet, store: LibraryStore) {
        self.facet = facet
        self.store = store
    }

    /// Loads the values off the main thread.
    func load() async {
        let store = self.store
        let kind = facet.storeKind
        let loaded = await Task.detached(priority: .userInitiated) {
            (try? store.facetValues(kind)) ?? []
        }.value
        values = loaded
        hasLoaded = true
    }

    /// Values matching the search: case- and diacritic-insensitive, any part of the name.
    var filtered: [FacetValue] {
        Self.filter(values, by: searchText)
    }

    nonisolated static func filter(_ values: [FacetValue], by text: String) -> [FacetValue] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return values }
        return values.filter { $0.name.localizedStandardContains(needle) }
    }

    /// Chosen values first (so they stay visible), then the rest; used when not searching.
    nonisolated static func ordered(_ values: [FacetValue], selected: [FilterValue]) -> [FacetValue] {
        let chosen = Set(selected)
        let first = values.filter { chosen.contains(FilterValue($0)) }
        return first + values.filter { !chosen.contains(FilterValue($0)) }
    }
}
