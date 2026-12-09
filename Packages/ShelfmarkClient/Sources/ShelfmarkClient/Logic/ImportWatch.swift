#if SHELFMARK
import Foundation

/// When to look for a downloaded book in the library, and when to stop.
///
/// On the owner's server a finished download goes to an incoming folder, through a virus scan,
/// and then into CWA's ingest: minutes, not seconds. Checks start after `firstCheck`, grow by
/// `multiplier` up to `maximumInterval`, and stop `giveUpAfter` after the download finished.
public struct ShelfmarkImportSchedule: Sendable, Codable, Equatable {
    public var firstCheck: TimeInterval
    public var multiplier: Double
    public var maximumInterval: TimeInterval
    public var giveUpAfter: TimeInterval

    public init(firstCheck: TimeInterval = 20, multiplier: Double = 1.6, maximumInterval: TimeInterval = 300,
                giveUpAfter: TimeInterval = 45 * 60) {
        self.firstCheck = firstCheck
        self.multiplier = multiplier
        self.maximumInterval = maximumInterval
        self.giveUpAfter = giveUpAfter
    }

    /// The give-up times offered in Settings (minutes).
    public static let giveUpChoices: [Int] = [15, 30, 45, 60, 120, 240]

    /// The wait before check number `index` (0-based): 20 s, 32 s, 51 s, … up to 5 min.
    public func interval(beforeCheck index: Int) -> TimeInterval {
        min(firstCheck * pow(multiplier, Double(max(index, 0))), maximumInterval)
    }
}

/// One downloaded book being looked for in the library.
public struct ShelfmarkImportWatchItem: Sendable, Codable, Equatable, Identifiable {
    public enum State: Sendable, Codable, Equatable {
        /// Downloaded; waiting for the library to import it.
        case waiting
        /// In the library.
        case arrived(bookID: Int)
        /// Not found within the schedule's give-up time.
        case gaveUp
    }

    /// The Shelfmark task id.
    public var id: String
    public var title: String
    public var authors: String
    public var isbns: [String]
    /// Only books added at or after this count (nil: any book).
    public var since: Date?
    /// When watching started (the download finished, or the user asked to check again).
    public var watchStartedAt: Date
    public var checks: Int
    public var nextCheckAt: Date
    public var state: State

    public init(id: String, title: String, authors: String, isbns: [String], since: Date?, watchStartedAt: Date,
                checks: Int = 0, nextCheckAt: Date, state: State = .waiting) {
        self.id = id
        self.title = title
        self.authors = authors
        self.isbns = isbns
        self.since = since
        self.watchStartedAt = watchStartedAt
        self.checks = checks
        self.nextCheckAt = nextCheckAt
        self.state = state
    }
}

/// The hand-off's state, persisted so a relaunch resumes it: which downloads are waiting for
/// the library, when each is next checked, and which arrived or were given up. Pure: time comes
/// in as arguments, so tests drive it with any clock.
public struct ShelfmarkImportWatch: Sendable, Codable, Equatable {
    public var schedule: ShelfmarkImportSchedule
    public private(set) var items: [ShelfmarkImportWatchItem] = []

    public init(schedule: ShelfmarkImportSchedule = ShelfmarkImportSchedule()) {
        self.schedule = schedule
    }

    public var waiting: [ShelfmarkImportWatchItem] { items.filter { $0.state == .waiting } }

    public func item(_ id: String) -> ShelfmarkImportWatchItem? { items.first { $0.id == id } }

    /// Starts watching a finished download. The first check is right away (a fast server may
    /// already have it); then the schedule applies. Watching the same task again restarts it.
    public mutating func add(id: String, title: String, authors: String, isbns: [String], since: Date?, now: Date) {
        items.removeAll { $0.id == id }
        items.append(ShelfmarkImportWatchItem(id: id, title: title, authors: authors, isbns: isbns, since: since,
                                              watchStartedAt: now, nextCheckAt: now))
        if items.count > 20 { items.removeFirst(items.count - 20) }
    }

    /// The earliest time a waiting item is due, if any.
    public var nextWake: Date? { waiting.map(\.nextCheckAt).min() }

    /// Waiting items due at `now`.
    public func due(now: Date) -> [ShelfmarkImportWatchItem] {
        waiting.filter { $0.nextCheckAt <= now }
    }

    /// The deadline of a waiting item.
    public func giveUpAt(_ item: ShelfmarkImportWatchItem) -> Date {
        item.watchStartedAt.addingTimeInterval(schedule.giveUpAfter)
    }

    /// Records one check of a waiting item. Returns its new state.
    @discardableResult
    public mutating func recordCheck(_ id: String, found bookID: Int?, now: Date) -> ShelfmarkImportWatchItem.State? {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].state == .waiting else { return nil }
        items[index].checks += 1
        if let bookID {
            items[index].state = .arrived(bookID: bookID)
        } else if now >= giveUpAt(items[index]) {
            items[index].state = .gaveUp
        } else {
            let next = now.addingTimeInterval(schedule.interval(beforeCheck: items[index].checks - 1))
            // The last check lands on the deadline, so "given up" always follows a real check.
            items[index].nextCheckAt = min(next, giveUpAt(items[index]))
        }
        return items[index].state
    }

    /// The book showed up outside a scheduled check (any library sync found it).
    public mutating func markArrived(_ id: String, bookID: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].state != .arrived(bookID: bookID) else { return }
        items[index].state = .arrived(bookID: bookID)
    }

    /// "Check Again" after giving up: a fresh schedule from now.
    public mutating func restart(_ id: String, now: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = .waiting
        items[index].checks = 0
        items[index].watchStartedAt = now
        items[index].nextCheckAt = now
    }

    public mutating func remove(_ id: String) {
        items.removeAll { $0.id == id }
    }

    public mutating func removeAll() {
        items = []
    }
}
#endif
