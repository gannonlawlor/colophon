#if SHELFMARK
import Foundation

/// Follows the downloads this device started, across successive `/api/status` snapshots, and
/// reports what happened to each. Pure state: the app feeds it snapshots and acts on events.
public struct ShelfmarkDownloadTracker: Sendable, Equatable {
    public enum Event: Sendable, Equatable {
        /// The task appeared or moved forward (state or progress).
        case progressed(ShelfmarkDownload)
        case completed(ShelfmarkDownload)
        case failed(ShelfmarkDownload)
        case cancelled(ShelfmarkDownload)
        /// Retried: went from a terminal state back to an active one.
        case restarted(ShelfmarkDownload)
        /// Not seen for `missingLimit` snapshots in a row (dismissed elsewhere, server restart).
        case lost(id: String, title: String)
    }

    public struct Watched: Sendable, Equatable {
        public var id: String
        public var title: String
        public var startedAt: Date
        public var last: ShelfmarkDownload?
        public var missedSnapshots = 0
    }

    public private(set) var watched: [String: Watched] = [:]
    /// Snapshots in a row a task may be absent before it counts as lost. The task may need a
    /// moment to show up after queueing.
    public var missingLimit: Int

    public init(missingLimit: Int = 5) {
        self.missingLimit = missingLimit
    }

    /// True while any watched download has not finished.
    public var hasActive: Bool { watched.values.contains { $0.last?.state.isTerminal != true } }

    public mutating func watch(id: String, title: String, at date: Date) {
        watched[id] = Watched(id: id, title: title, startedAt: date)
    }

    public mutating func stopWatching(id: String) {
        watched[id] = nil
    }

    /// Applies one snapshot; returns the events in a stable order. Finished tasks stay watched
    /// (so a retry is noticed) until `stopWatching`.
    public mutating func apply(_ status: ShelfmarkQueue) -> [Event] {
        var events: [Event] = []
        for id in watched.keys.sorted() {
            guard var entry = watched[id] else { continue }
            guard let task = status.task(id: id) ?? Self.matchByTitle(entry, in: status) else {
                if entry.last?.state.isTerminal != true {
                    entry.missedSnapshots += 1
                    if entry.missedSnapshots >= missingLimit {
                        events.append(.lost(id: id, title: entry.title))
                        watched[id] = nil
                        continue
                    }
                }
                watched[id] = entry
                continue
            }
            entry.missedSnapshots = 0
            let previous = entry.last
            entry.last = task
            watched[id] = entry
            if let event = Self.event(from: previous, to: task) { events.append(event) }
        }
        return events
    }

    /// A requester sees an approved download under an opaque id; fall back to one active task with
    /// the same title that started after we began watching.
    private static func matchByTitle(_ entry: Watched, in status: ShelfmarkQueue) -> ShelfmarkDownload? {
        let candidates = status.tasks.filter {
            $0.title.caseInsensitiveCompare(entry.title) == .orderedSame
                && ($0.addedTime ?? .distantFuture) >= entry.startedAt.addingTimeInterval(-5)
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    static func event(from previous: ShelfmarkDownload?, to task: ShelfmarkDownload) -> Event? {
        if let previous, previous.state == task.state, previous.progress == task.progress,
           previous.statusMessage == task.statusMessage {
            return nil
        }
        if let previous, previous.state.isTerminal, task.state.isActive { return .restarted(task) }
        if let previous, previous.state.isTerminal, previous.state == task.state { return nil }
        switch task.state {
        case .complete: return .completed(task)
        case .error: return .failed(task)
        case .cancelled: return .cancelled(task)
        default: return .progressed(task)
        }
    }
}
#endif
