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

/// After a download this device started completes, waits for the book to reach the CWA
/// library (CWA ingests Shelfmark's output folder), then says so with a way to open it.
@MainActor
@Observable
final class ShelfmarkHandoff {
    struct Notice: Identifiable, Equatable {
        enum Kind: Equatable {
            /// Downloaded; syncing the library to find it.
            case arriving
            /// In the library.
            case arrived(bookID: Int, needsAttention: Bool)
            /// Not found within the window.
            case stillProcessing
            case failed(String)
        }

        let id: UUID
        var title: String
        var kind: Kind
    }

    private(set) var notices: [Notice] = []
    /// How long to look for the book after the download completes.
    var window: TimeInterval = 180
    /// Only books added since the download started count (off for the UI-test stub server, whose
    /// "downloads" are books already in the test library).
    var requiresNewArrival = true
    private let bridge: any ShelfmarkLibraryBridge
    private let navigator: AppNavigator
    private let clock: any ShelfmarkClock
    private var tasks: [UUID: Task<Void, Never>] = [:]

    init(bridge: any ShelfmarkLibraryBridge, navigator: AppNavigator, clock: any ShelfmarkClock) {
        self.bridge = bridge
        self.navigator = navigator
        self.clock = clock
    }

    /// The newest notice (the overlay shows one at a time).
    var current: Notice? { notices.last }

    func handle(_ event: ShelfmarkDownloadTracker.Event, for download: WatchedShelfmarkDownload) {
        switch event {
        case .completed:
            begin(download)
        case .failed(let task):
            post(Notice(id: UUID(), title: download.title,
                        kind: .failed(task.statusMessage ?? "Shelfmark could not download it.")))
        case .progressed, .restarted, .cancelled, .lost:
            break
        }
    }

    /// Syncs and looks for the book for up to `window` seconds.
    func begin(_ download: WatchedShelfmarkDownload) {
        let id = UUID()
        post(Notice(id: id, title: download.title, kind: .arriving))
        let bridge = self.bridge
        // A little slack: the server clock and this device's may differ.
        let since = requiresNewArrival ? download.startedAt.addingTimeInterval(-600) : nil
        tasks[id] = Task { [weak self, clock, window] in
            let outcome = try? await ShelfmarkBoundedPoll.run(
                window: window, backoff: ShelfmarkBackoff(initial: 5, multiplier: 1.5, maximum: 30), clock: clock
            ) { () -> Int? in
                await bridge.syncLibrary()
                return await bridge.arrivedBook(title: download.title, authors: download.authors, isbns: download.isbns, since: since)
            }
            guard let self, !Task.isCancelled else { return }
            switch outcome {
            case .found(let bookID):
                let attention = await bridge.needsAttention(bookID: bookID)
                self.update(id, kind: .arrived(bookID: bookID, needsAttention: attention))
                self.navigator.highlightedBook = bookID
            case .timedOut, nil:
                self.update(id, kind: .stillProcessing)
            }
            self.tasks[id] = nil
        }
    }

    func dismiss(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        notices.removeAll { $0.id == id }
    }

    func openBook(_ notice: Notice) {
        guard case .arrived(let bookID, _) = notice.kind else { return }
        navigator.openBook(bookID)
        dismiss(notice.id)
    }

    func reset() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        notices = []
    }

    private func post(_ notice: Notice) {
        notices.append(notice)
        if notices.count > 5 { notices.removeFirst(notices.count - 5) }
    }

    private func update(_ id: UUID, kind: Notice.Kind) {
        guard let index = notices.firstIndex(where: { $0.id == id }) else { return }
        notices[index].kind = kind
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
