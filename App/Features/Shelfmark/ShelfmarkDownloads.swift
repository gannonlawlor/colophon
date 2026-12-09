#if SHELFMARK
import Foundation
import Observation
import os

/// A download this device started, remembered across launches until it finishes.
struct WatchedShelfmarkDownload: Codable, Sendable, Equatable, Identifiable {
    var taskID: String
    var title: String
    var authors: String
    var isbns: [String]
    var source: String
    var format: String?
    var startedAt: Date
    var id: String { taskID }
}

/// The queue as the Downloads screen shows it, and the poller behind it.
///
/// Polls `/api/activity/snapshot` only while a Downloads screen is visible or a download this
/// device started is still moving, and never while the app is in the background. Intervals
/// start at 2 s, grow ×1.5 to 30 s while nothing changes, and back off further on errors.
@MainActor
@Observable
final class ShelfmarkDownloadsModel {
    private(set) var activity: ShelfmarkActivity?
    private(set) var lastError: String?
    private(set) var isPolling = false
    private(set) var watched: [WatchedShelfmarkDownload] = []
    /// Ids being cancelled or retried (buttons show progress).
    private(set) var busy: Set<String> = []

    var client: ShelfmarkClient? {
        didSet { if client !== oldValue { activity = nil; updatePolling() } }
    }
    /// Events for downloads this device started (the hand-off listens).
    var onEvent: (@MainActor (ShelfmarkDownloadTracker.Event, WatchedShelfmarkDownload) -> Void)?

    private var tracker = ShelfmarkDownloadTracker()
    private var viewers = 0
    private var isForeground = true
    private var pollTask: Task<Void, Never>?
    private var backoff = ShelfmarkBackoff(initial: 2, multiplier: 1.5, maximum: 30, errorMaximum: 120)
    private let clock: any ShelfmarkClock
    private let defaults: UserDefaults
    private static let watchedKey = "shelfmark.watchedDownloads"
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "ShelfmarkDownloads")

    init(defaults: UserDefaults, clock: any ShelfmarkClock) {
        self.defaults = defaults
        self.clock = clock
        if let data = defaults.data(forKey: Self.watchedKey),
           let saved = try? JSONDecoder().decode([WatchedShelfmarkDownload].self, from: data) {
            watched = saved
            for item in saved { tracker.watch(id: item.taskID, title: item.title, at: item.startedAt) }
        }
    }

    /// Whether the poller should be running right now.
    var shouldPoll: Bool {
        client != nil && isForeground && (viewers > 0 || tracker.hasActive)
    }

    /// Downloads not dismissed, newest first.
    var tasks: [ShelfmarkDownload] { activity?.visibleTasks ?? [] }
    var active: [ShelfmarkDownload] { tasks.filter { $0.state.isActive } }
    var finished: [ShelfmarkDownload] { tasks.filter { $0.state.isTerminal } }
    var activeCount: Int { active.count }

    func isWatched(_ taskID: String) -> Bool { watched.contains { $0.taskID == taskID } }

    // MARK: Lifecycle

    func viewAppeared() {
        viewers += 1
        backoff.reset()
        updatePolling()
    }

    func viewDisappeared() {
        viewers = max(0, viewers - 1)
        updatePolling()
    }

    func setForeground(_ foreground: Bool) {
        isForeground = foreground
        if foreground { backoff.reset() }
        updatePolling()
    }

    /// After (re)connecting.
    func resume() {
        backoff.reset()
        updatePolling()
    }

    func reset() {
        pollTask?.cancel()
        pollTask = nil
        isPolling = false
        activity = nil
        lastError = nil
        watched = []
        tracker = ShelfmarkDownloadTracker()
        save()
    }

    /// Follows a download this device just queued.
    func watch(taskID: String, book: ShelfmarkBook, release: ShelfmarkRelease) {
        let item = WatchedShelfmarkDownload(taskID: taskID, title: book.title, authors: book.authorLine, isbns: book.isbns,
                                            source: release.source, format: release.format, startedAt: clock.now)
        watched.removeAll { $0.taskID == taskID }
        watched.append(item)
        tracker.watch(id: taskID, title: book.title, at: item.startedAt)
        save()
        backoff.reset()
        updatePolling()
    }

    private func forget(_ taskID: String) {
        watched.removeAll { $0.taskID == taskID }
        tracker.stopWatching(id: taskID)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(watched) { defaults.set(data, forKey: Self.watchedKey) }
    }

    // MARK: Polling

    private func updatePolling() {
        if shouldPoll {
            guard pollTask == nil else { return }
            isPolling = true
            pollTask = Task { [weak self] in await self?.pollLoop() }
        } else {
            pollTask?.cancel()
            pollTask = nil
            isPolling = false
        }
    }

    private func pollLoop() async {
        while !Task.isCancelled, shouldPoll {
            let interval = await pollOnce()
            do { try await clock.sleep(seconds: interval) } catch { break }
        }
        if !Task.isCancelled {
            pollTask = nil
            isPolling = false
            // Conditions may have changed while the last sleep ran.
            if shouldPoll { updatePolling() }
        }
    }

    /// One poll; returns how long to wait before the next.
    @discardableResult
    func pollOnce() async -> TimeInterval {
        guard let client else { return backoff.initial }
        do {
            let snapshot = try await client.activity()
            guard client === self.client else { return backoff.initial }
            let changed = snapshot != activity
            activity = snapshot
            lastError = nil
            apply(tracker.apply(snapshot.status))
            return backoff.next(changed: changed)
        } catch is CancellationError {
            return backoff.initial
        } catch {
            lastError = ShelfmarkCenter.message(for: error)
            return backoff.nextAfterError()
        }
    }

    private func apply(_ events: [ShelfmarkDownloadTracker.Event]) {
        for event in events {
            guard let item = watchedItem(for: event) else { continue }
            onEvent?(event, item)
            // Failed ones stay watched so a retry is followed; the rest are done.
            switch event {
            case .completed, .cancelled, .lost: forget(item.taskID)
            case .progressed, .restarted, .failed: break
            }
        }
    }

    /// The watched entry an event is about (by id; the tracker also matches opaque ids by title).
    private func watchedItem(for event: ShelfmarkDownloadTracker.Event) -> WatchedShelfmarkDownload? {
        switch event {
        case .progressed(let task), .restarted(let task), .completed(let task), .failed(let task), .cancelled(let task):
            if let item = watched.first(where: { $0.taskID == task.id }) { return item }
            let key = tracker.watched.first { $0.value.last?.id == task.id }?.key
            return key.flatMap { key in watched.first { $0.taskID == key } }
        case .lost(let id, _):
            return watched.first { $0.taskID == id }
        }
    }

    // MARK: Actions

    func cancel(_ task: ShelfmarkDownload) async {
        await perform(task.id) { try await $0.cancelDownload(id: task.id) }
    }

    func retry(_ task: ShelfmarkDownload) async {
        await perform(task.id) { try await $0.retryDownload(id: task.id) }
    }

    /// Dismisses every finished download (they stay in Shelfmark's history).
    func clearFinished() async {
        let items = finished.map { ShelfmarkActivityItem.download($0.id) }
        guard let client, !items.isEmpty else { return }
        do {
            try await client.dismiss(items)
        } catch {
            lastError = ShelfmarkCenter.message(for: error)
        }
        await pollOnce()
    }

    private func perform(_ id: String, _ action: @escaping @Sendable (ShelfmarkClient) async throws -> Void) async {
        guard let client else { return }
        busy.insert(id)
        defer { busy.remove(id) }
        do {
            try await action(client)
            lastError = nil
        } catch {
            lastError = ShelfmarkCenter.message(for: error)
        }
        backoff.reset()
        await pollOnce()
        updatePolling()
    }
}
#endif
