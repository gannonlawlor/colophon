import Foundation
import LibraryStore
import Observation

/// Metadata a book lacks, for triage at a glance.
enum MetadataGap: String, CaseIterable, Sendable, Identifiable {
    case cover, description, tags, series, identifiers

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cover: "cover"
        case .description: "description"
        case .tags: "tags"
        case .series: "series"
        case .identifiers: "identifiers"
        }
    }

    var systemImage: String {
        switch self {
        case .cover: "photo"
        case .description: "text.alignleft"
        case .tags: "tag"
        case .series: "books.vertical"
        case .identifiers: "barcode"
        }
    }

    /// The gaps of a book. Identifiers count only once they are known (they load on demand),
    /// so an unknown value is never reported as missing.
    static func gaps(for facts: MetadataFacts) -> [MetadataGap] {
        var gaps: [MetadataGap] = []
        if !facts.hasCover { gaps.append(.cover) }
        if !facts.hasDescription { gaps.append(.description) }
        if facts.tagCount == 0 { gaps.append(.tags) }
        if !facts.hasSeries { gaps.append(.series) }
        if facts.identifiersLoaded, facts.identifierCount == 0 { gaps.append(.identifiers) }
        return gaps
    }

    /// "Missing cover, description and tags" for VoiceOver.
    static func accessibilityDescription(_ gaps: [MetadataGap]) -> String? {
        guard !gaps.isEmpty else { return nil }
        return "Missing " + gaps.map(\.title).formatted(.list(type: .and))
    }
}

/// Tracks visits to the Recently Added tab: the tab's badge counts books added since the last
/// visit, and during a visit the books that were new when it began stay marked.
@MainActor
@Observable
final class RecentlyAddedVisits {
    /// Books added after this are new for the current visit (`nil`: nothing is marked).
    private(set) var highlightSince: Date?
    /// The badge's reference date (the last visit).
    private(set) var lastVisit: Date

    private let preferences: BrowsingPreferences
    private let now: () -> Date

    init(preferences: BrowsingPreferences, now: @escaping () -> Date = Date.init) {
        self.preferences = preferences
        self.now = now
        if let stored = preferences.recentlyAddedLastVisit {
            lastVisit = stored
        } else {
            // First run: nothing that is already in the library counts as new.
            let start = now()
            preferences.recentlyAddedLastVisit = start
            lastVisit = start
        }
    }

    /// The tab was opened: mark what arrived since the previous visit and reset the badge.
    func beginVisit() {
        highlightSince = lastVisit
        let visit = now()
        lastVisit = visit
        preferences.recentlyAddedLastVisit = visit
    }

    func isNew(_ book: BookListItem) -> Bool {
        guard let highlightSince else { return false }
        return book.dateAdded > highlightSince
    }
}

/// Recently added books grouped by day, growing in steps as the user scrolls.
@MainActor
@Observable
final class RecentlyAddedViewModel {
    static let step = 150

    private(set) var sections: [RecentlyAddedSection] = []
    private(set) var hasLoaded = false
    private(set) var limit = RecentlyAddedViewModel.step
    private let store: LibraryStore
    let calendar: Calendar

    init(store: LibraryStore, calendar: Calendar = .current) {
        self.store = store
        self.calendar = calendar
    }

    var bookCount: Int { sections.reduce(0) { $0 + $1.entries.count } }

    /// Follows the store at the current limit; restarted by the view when the limit grows.
    func run() async {
        do {
            for try await value in store.observeRecentlyAdded(limit: limit, calendar: calendar) {
                sections = value
                hasLoaded = true
            }
        } catch {}
    }

    /// The last row appeared: show more if there may be more.
    func didReachEnd() {
        guard bookCount >= limit else { return }
        limit += Self.step
    }

    /// "Today", "Yesterday", the weekday within the last week, otherwise the date.
    static func header(for day: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let startOfToday = calendar.startOfDay(for: now)
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday), day >= weekAgo, day < startOfToday {
            return day.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
        }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.wide).day()
        if !sameYear { style = style.year() }
        return day.formatted(style)
    }
}
