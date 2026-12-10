import Foundation
import LibraryStore

/// How a book collection is laid out.
enum BookLayout: String, CaseIterable, Sendable {
    case grid, list
}

/// Per-device browsing preferences in `UserDefaults`: the library's layout and sort, and when
/// the Recently Added tab was last visited.
struct BrowsingPreferences {
    let defaults: UserDefaults

    private enum Key {
        static let layout = "browsing.layout"
        static let sort = "browsing.sort"
        static let ascending = "browsing.ascending"
        static let recentVisit = "browsing.recentlyAdded.lastVisit"
        static let recentAttentionExpanded = "browsing.recentlyAdded.attentionExpanded"
        static let recentlyAddedTab = "tabs.recentlyAdded"
        static let shelvesTab = "tabs.shelves"
    }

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
        get { defaults.object(forKey: Key.ascending) as? Bool ?? sort.defaultAscending }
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

    /// Whether Recently Added and Shelves have a tab on iPhone (off: under the Library's Filters).
    var showsRecentlyAddedTab: Bool {
        get { defaults.bool(forKey: Key.recentlyAddedTab) }
        nonmutating set { defaults.set(newValue, forKey: Key.recentlyAddedTab) }
    }

    var showsShelvesTab: Bool {
        get { defaults.bool(forKey: Key.shelvesTab) }
        nonmutating set { defaults.set(newValue, forKey: Key.shelvesTab) }
    }

    /// The visit marker belongs to the library that was signed out of; layout and sort stay.
    func resetForSignOut() {
        defaults.removeObject(forKey: Key.recentVisit)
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
