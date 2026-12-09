#if SHELFMARK
import Foundation
import LibraryStore
import Observation

/// What the hand-off needs from the library side. `AppModel` provides the live one; tests stub it.
protocol ShelfmarkLibraryBridge: Sendable {
    /// A quick sync with the CWA server (waits for it to finish).
    func syncLibrary() async
    /// The library book that arrived for this download: matched by ISBN, then title and author,
    /// added at or after `since` (nil: any time).
    func arrivedBook(title: String, authors: String, isbns: [String], since: Date?) async -> Int?
    /// Whether the book scores on an enabled needs-attention rule.
    func needsAttention(bookID: Int) async -> Bool
}

/// After a download this device started completes, watches for the book to reach the CWA
/// library (Shelfmark's output → the server's scanning and ingest), then says so with a way to
/// open it.
///
/// The watch is measured in minutes: checks back off from 20 s to 5 min and stop after the
/// configurable give-up time (45 min by default). It pauses while the app is in the background,
/// resumes in the foreground, and is persisted so a relaunch picks it up. Any library sync that
/// finds the book resolves it at once.
@MainActor
@Observable
final class ShelfmarkHandoff {
    struct Notice: Identifiable, Equatable {
        enum Kind: Equatable {
            /// Downloaded; waiting for the library to import it.
            case waitingForImport
            /// In the library.
            case arrived(bookID: Int, needsAttention: Bool)
            /// Not found within the give-up time.
            case gaveUp(minutes: Int)
            case failed(String)
        }

        /// The Shelfmark task id (one notice per download).
        let id: String
        var title: String
        var kind: Kind
    }

    private(set) var notices: [Notice] = []
    /// The persisted watch (also read by the Downloads screen).
    private(set) var watch: ShelfmarkImportWatch
    /// Only books added since the download started count (off for the UI-test stub server, whose
    /// "downloads" are books already in the test library).
    var requiresNewArrival = true
    /// When to look and when to stop. Changing it keeps the items being watched.
    var schedule: ShelfmarkImportSchedule {
        get { watch.schedule }
        set { watch.schedule = newValue; save(); reschedule() }
    }

    private let bridge: any ShelfmarkLibraryBridge
    private let navigator: AppNavigator
    private let clock: any ShelfmarkClock
    private let defaults: UserDefaults?
    private var isForeground = true
    private var loop: Task<Void, Never>?
    /// Bumped whenever the loop is replaced, so an old loop never writes after a new one starts.
    private var loopGeneration = 0
    static let watchKey = "shelfmark.importWatch"
    static let giveUpKey = "shelfmark.importGiveUpMinutes"

    init(bridge: any ShelfmarkLibraryBridge, navigator: AppNavigator, clock: any ShelfmarkClock, defaults: UserDefaults? = nil) {
        self.bridge = bridge
        self.navigator = navigator
        self.clock = clock
        self.defaults = defaults
        var restored = defaults?.data(forKey: Self.watchKey)
            .flatMap { try? JSONDecoder().decode(ShelfmarkImportWatch.self, from: $0) } ?? ShelfmarkImportWatch()
        if let minutes = defaults?.object(forKey: Self.giveUpKey) as? Int, minutes > 0 {
            restored.schedule.giveUpAfter = TimeInterval(minutes * 60)
        }
        watch = restored
        let minutes = Int(restored.schedule.giveUpAfter / 60)
        notices = restored.items.map { Self.notice(for: $0, giveUpMinutes: minutes) }
        reschedule()
    }

    /// The newest notice (the overlay shows one at a time).
    var current: Notice? { notices.last }

    /// The give-up time in whole minutes (Settings).
    var giveUpMinutes: Int {
        get { Int(watch.schedule.giveUpAfter / 60) }
        set {
            defaults?.set(newValue, forKey: Self.giveUpKey)
            schedule.giveUpAfter = TimeInterval(newValue * 60)
        }
    }

    /// The watch entry for a download (the Downloads screen shows its state).
    func importState(taskID: String) -> ShelfmarkImportWatchItem? { watch.item(taskID) }

    func handle(_ event: ShelfmarkDownloadTracker.Event, for download: WatchedShelfmarkDownload) {
        switch event {
        case .completed:
            begin(download)
        case .failed(let task):
            post(Notice(id: download.taskID, title: download.title,
                        kind: .failed(task.statusMessage ?? "Shelfmark could not download it.")))
        case .progressed, .restarted, .cancelled, .lost:
            break
        }
    }

    /// Starts watching for a finished download in the library.
    func begin(_ download: WatchedShelfmarkDownload) {
        // A little slack: the server clock and this device's may differ.
        let since = requiresNewArrival ? download.startedAt.addingTimeInterval(-600) : nil
        watch.add(id: download.taskID, title: download.title, authors: download.authors, isbns: download.isbns,
                  since: since, now: clock.now)
        post(Notice(id: download.taskID, title: download.title, kind: .waitingForImport))
        save()
        reschedule()
    }

    /// "Check Again" after giving up.
    func checkAgain(_ id: String) {
        watch.restart(id, now: clock.now)
        update(id, kind: .waitingForImport)
        save()
        reschedule()
    }

    /// Foreground: resume (a check that fell due while away runs now). Background: pause.
    func setForeground(_ foreground: Bool) {
        guard foreground != isForeground else { return }
        isForeground = foreground
        reschedule()
    }

    /// Any library sync finished: a book that arrived on its own resolves its notice at once.
    /// Only looks in the local library (no sync of its own) and leaves the loop alone: the loop
    /// reads the remaining waiting items afresh on each turn.
    func libraryDidSync() async {
        var changed = false
        for item in watch.waiting {
            if let bookID = await bridge.arrivedBook(title: item.title, authors: item.authors, isbns: item.isbns, since: item.since),
               watch.item(item.id)?.state == .waiting {
                watch.markArrived(item.id, bookID: bookID)
                await announceArrival(item, bookID: bookID)
                changed = true
            }
        }
        guard changed else { return }
        save()
        // Nothing left to look for: stop the sleeping loop (never starts a new one here).
        if watch.waiting.isEmpty { reschedule() }
    }

    /// Hides the notice. A waiting download stays watched (the Downloads screen still shows it);
    /// an arrived or given-up one is forgotten.
    func dismiss(_ id: String) {
        notices.removeAll { $0.id == id }
        if watch.item(id)?.state != .waiting {
            watch.remove(id)
            save()
        }
    }

    func openBook(_ notice: Notice) {
        guard case .arrived(let bookID, _) = notice.kind else { return }
        navigator.openBook(bookID)
        dismiss(notice.id)
    }

    func reset() {
        loop?.cancel()
        loop = nil
        loopGeneration += 1
        watch.removeAll()
        notices = []
        save()
    }

    // MARK: - The loop

    /// Replaces the loop for the current state: one task sleeps until the earliest due check,
    /// syncs once for everything due, and records each result.
    private func reschedule() {
        loop?.cancel()
        loop = nil
        loopGeneration += 1
        guard isForeground, !watch.waiting.isEmpty else { return }
        let generation = loopGeneration
        loop = Task { [weak self, clock] in
            while !Task.isCancelled {
                guard let self, self.loopGeneration == generation, let wake = self.watch.nextWake else { return }
                let delay = wake.timeIntervalSince(clock.now)
                if delay > 0 {
                    do { try await clock.sleep(seconds: delay) } catch { return }
                }
                guard self.loopGeneration == generation, !Task.isCancelled else { return }
                await self.runDueChecks(generation: generation)
            }
        }
    }

    private func runDueChecks(generation: Int) async {
        let due = watch.due(now: clock.now)
        guard !due.isEmpty else { return }
        await bridge.syncLibrary()
        guard loopGeneration == generation, !Task.isCancelled else { return }
        for item in due {
            let found = await bridge.arrivedBook(title: item.title, authors: item.authors, isbns: item.isbns, since: item.since)
            guard loopGeneration == generation else { return }
            switch watch.recordCheck(item.id, found: found, now: clock.now) {
            case .arrived(let bookID):
                await announceArrival(item, bookID: bookID)
            case .gaveUp:
                update(item.id, kind: .gaveUp(minutes: giveUpMinutes), repost: true)
            case .waiting, nil:
                break
            }
        }
        save()
    }

    private func announceArrival(_ item: ShelfmarkImportWatchItem, bookID: Int) async {
        let attention = await bridge.needsAttention(bookID: bookID)
        update(item.id, kind: .arrived(bookID: bookID, needsAttention: attention), repost: true)
        navigator.highlightedBook = bookID
    }

    // MARK: - Notices and persistence

    private static func notice(for item: ShelfmarkImportWatchItem, giveUpMinutes: Int) -> Notice {
        switch item.state {
        case .waiting: Notice(id: item.id, title: item.title, kind: .waitingForImport)
        case .arrived(let bookID): Notice(id: item.id, title: item.title, kind: .arrived(bookID: bookID, needsAttention: false))
        case .gaveUp: Notice(id: item.id, title: item.title, kind: .gaveUp(minutes: giveUpMinutes))
        }
    }

    private func post(_ notice: Notice) {
        notices.removeAll { $0.id == notice.id }
        notices.append(notice)
        if notices.count > 5 { notices.removeFirst(notices.count - 5) }
    }

    /// Updates a notice; `repost` brings it back (and to the front) if the user had hidden it.
    private func update(_ id: String, kind: Notice.Kind, repost: Bool = false) {
        if let index = notices.firstIndex(where: { $0.id == id }) {
            var notice = notices[index]
            notice.kind = kind
            if repost { post(notice) } else { notices[index] = notice }
        } else if repost, let item = watch.item(id) {
            post(Notice(id: id, title: item.title, kind: kind))
        }
    }

    private func save() {
        guard let defaults else { return }
        if let data = try? JSONEncoder().encode(watch) { defaults.set(data, forKey: Self.watchKey) }
    }
}

/// The live bridge: `AppModel`'s quick sync and the Phase 5 library matcher.
struct LiveShelfmarkLibraryBridge: ShelfmarkLibraryBridge {
    let sync: @Sendable () async -> Void
    let store: LibraryStore
    let attentionRules: @Sendable () async -> [AttentionRule]

    func syncLibrary() async { await sync() }

    func arrivedBook(title: String, authors: String, isbns: [String], since: Date?) async -> Int? {
        Self.arrivedBook(in: store, title: title, authors: authors, isbns: isbns, since: since)
    }

    static func arrivedBook(in store: LibraryStore, title: String, authors: String, isbns: [String], since: Date?) -> Int? {
        var candidates: [Int] = []
        for raw in isbns {
            if let isbn = try? ISBN(raw) { candidates += (try? store.libraryBooks(isbn: isbn)) ?? [] }
        }
        candidates += (try? store.libraryBooks(title: title, authors: authors)) ?? []
        guard !candidates.isEmpty else { return nil }
        let books = (try? store.books(ids: Array(Set(candidates)))) ?? []
        let eligible = books.filter { since == nil || $0.dateAdded >= since! }
        // The newest match is the one that just arrived.
        return eligible.max { $0.dateAdded < $1.dateAdded }?.id
    }

    func needsAttention(bookID: Int) async -> Bool {
        let rules = await attentionRules()
        return !((try? store.attentionRules(forBookID: bookID, among: rules)) ?? []).isEmpty
    }
}
#endif
