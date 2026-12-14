import Foundation
import LibraryStore

/// How a book collection is laid out.
enum BookLayout: String, CaseIterable, Sendable {
    case grid, list
}

/// Per-device browsing preferences in `UserDefaults`: the library's layout and sort, and when
/// Recently Added was last visited.
struct BrowsingPreferences {
    let defaults: UserDefaults

    private enum Key {
        static let layout = "browsing.layout"
        static let sort = "browsing.sort"
        static let ascending = "browsing.ascending"
        static let recentVisit = "browsing.recentlyAdded.lastVisit"
        static let recentAttentionExpanded = "browsing.recentlyAdded.attentionExpanded"
        static let recentSearches = "browsing.search.recent"
    }

    static let maxRecentSearches = 6

    var layout: BookLayout {
        get { defaults.string(forKey: Key.layout).flatMap(BookLayout.init(rawValue:)) ?? .grid }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.layout) }
    }

    var sort: BookSort {
        get { defaults.string(forKey: Key.sort).flatMap(BookSort.init(rawValue:)) ?? .dateAdded }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.sort) }
    }

    /// Defaults to the natural direction of the stored sort (newest first, A to Z).
    var ascending: Bool {
        get { defaults.storedBool(forKey: Key.ascending) ?? sort.defaultAscending }
        nonmutating set { defaults.set(newValue, forKey: Key.ascending) }
    }

    /// When the Recently Added tab was last opened; `nil` before the first time.
    var recentlyAddedLastVisit: Date? {
        get { defaults.object(forKey: Key.recentVisit) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Key.recentVisit) }
    }

    /// Whether the Needs Attention card at the top of Recently Added is expanded (collapsed by default).
    var isRecentlyAddedAttentionExpanded: Bool {
        get { defaults.bool(forKey: Key.recentAttentionExpanded) }
        nonmutating set { defaults.set(newValue, forKey: Key.recentAttentionExpanded) }
    }

    /// Recent search queries, newest first (cleared on sign-out).
    var recentSearches: [String] {
        get { defaults.stringArray(forKey: Key.recentSearches) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Key.recentSearches) }
    }

    /// Saves a non-empty search query at the front of `recentSearches`, deduplicating
    /// case-insensitively and capping at `maxRecentSearches`.
    func recordSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = recentSearches.filter { $0.localizedCaseInsensitiveCompare(trimmed) != .orderedSame }
        updated.insert(trimmed, at: 0)
        if updated.count > Self.maxRecentSearches {
            updated.removeSubrange(Self.maxRecentSearches...)
        }
        recentSearches = updated
    }

    func removeRecentSearch(_ query: String) {
        recentSearches = recentSearches.filter { $0 != query }
    }

    func clearRecentSearches() {
        defaults.removeObject(forKey: Key.recentSearches)
    }

    /// The visit marker and recent searches belong to the library that was signed out of; layout and sort stay.
    func resetForSignOut() {
        defaults.removeObject(forKey: Key.recentVisit)
        defaults.removeObject(forKey: Key.recentSearches)
    }
}

extension BookSort {
    /// Date added reads best newest first; the others A to Z.
    var defaultAscending: Bool { self != .dateAdded }

    var title: String {
        switch self {
        case .dateAdded: "Date Added"
        case .title: "Title"
        case .author: "Author"
        case .series: "Series"
        }
    }

    /// Labels for the two directions, in the words that fit the sort.
    func directionTitle(ascending: Bool) -> String {
        switch self {
        case .dateAdded: ascending ? "Oldest First" : "Newest First"
        case .title, .author: ascending ? "A to Z" : "Z to A"
        case .series: ascending ? "Series A to Z" : "Series Z to A"
        }
    }
}
