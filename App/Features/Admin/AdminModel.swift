import CWAClient
import Foundation
import LibraryStore
import Observation

/// What the admin screens need from the server; `live` uses the client, tests use stubs.
struct AdminService: Sendable {
    var serverBookCount: @Sendable () async throws -> Int
    var refreshLibrary: @Sendable () async throws -> String
    var refreshMessages: @Sendable () async throws -> [String]
    var tasks: @Sendable () async throws -> [ServerTask]
    var convertStatus: @Sendable () async throws -> BackgroundJobStatus
    var fixerStatus: @Sendable () async throws -> BackgroundJobStatus
    var duplicateStatus: @Sendable () async throws -> DuplicateStatus
    var duplicateGroups: @Sendable () async throws -> [DuplicateGroup]
    var scan: @Sendable () async throws -> DuplicateScanResult
    var dismiss: @Sendable (_ hash: String) async throws -> Void
    var undismiss: @Sendable (_ hash: String) async throws -> Void
    var preview: @Sendable (_ strategy: DuplicateStrategy) async throws -> DuplicateResolutionPreview

    static func live(client: CWAClient) -> AdminService {
        AdminService(
            serverBookCount: { try await client.listBooks(offset: 0, limit: 1).totalNotFiltered },
            refreshLibrary: { try await client.refreshLibrary() },
            refreshMessages: { try await client.libraryRefreshMessages() },
            tasks: { try await client.serverTasks() },
            convertStatus: { try await client.convertLibraryStatus() },
            fixerStatus: { try await client.epubFixerStatus() },
            duplicateStatus: { try await client.duplicateStatus() },
            duplicateGroups: { try await client.duplicateGroups() },
            scan: { try await client.triggerDuplicateScan() },
            dismiss: { hash in try await client.dismissDuplicateGroup(hash) },
            undismiss: { hash in try await client.undismissDuplicateGroup(hash) },
            preview: { strategy in try await client.previewDuplicateResolution(strategy) }
        )
    }
}

/// Groups dismissed from this device, so they can be restored (the server's page no longer
/// lists a dismissed group). Kept in the preferences defaults.
struct DismissedDuplicates {
    struct Entry: Codable, Equatable, Identifiable {
        var hash: String
        var title: String
        var author: String
        var date: Date
        var id: String { hash }
    }

    let defaults: UserDefaults
    static let key = "admin.dismissedDuplicates"

    var entries: [Entry] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    func add(_ group: DuplicateGroup, at date: Date = Date()) {
        var list = entries.filter { $0.hash != group.hash }
        list.insert(Entry(hash: group.hash, title: group.title, author: group.author, date: date), at: 0)
        save(list)
    }

    func remove(_ hash: String) {
        save(entries.filter { $0.hash != hash })
    }

    private func save(_ list: [Entry]) {
        defaults.set(try? JSONEncoder().encode(list), forKey: Self.key)
    }
}

/// A server resolution preview arranged for reading: per group, the copy the server would keep
/// and the copies it would delete, with titles from the duplicates page. Read-only: the app
/// never asks the server to execute a resolution (it would resolve every group at once).
struct DuplicatePreviewModel: Equatable {
    struct Copy: Equatable, Identifiable {
        var id: Int
        var title: String
        var formats: [String]
        var added: String?
    }

    struct Group: Equatable, Identifiable {
        var hash: String
        var title: String
        var author: String
        var kept: Copy
        var deleted: [Copy]
        var id: String { hash }
    }

    var strategy: DuplicateStrategy
    var groups: [Group]
    var message: String?
    var errors: [String]

    var deletedCount: Int { groups.reduce(0) { $0 + $1.deleted.count } }

    init(strategy: DuplicateStrategy, preview: DuplicateResolutionPreview, known: [DuplicateGroup]) {
        self.strategy = strategy
        message = preview.entries.isEmpty ? (preview.message ?? "No unresolved duplicates.") : nil
        errors = preview.errors
        let byHash = Dictionary(known.map { ($0.hash, $0) }, uniquingKeysWith: { first, _ in first })
        groups = preview.entries.map { entry in
            let books = Dictionary((byHash[entry.groupHash]?.books ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            func copy(_ id: Int, formats: [String], added: String?) -> Copy {
                let book = books[id]
                return Copy(id: id, title: book?.title ?? entry.title, formats: formats.isEmpty ? (book?.formats ?? []) : formats,
                            added: added ?? book?.added)
            }
            return Group(hash: entry.groupHash, title: entry.title, author: entry.author,
                         kept: copy(entry.keptBookID, formats: entry.keptFormats, added: entry.keptAdded),
                         deleted: entry.removed.map { copy($0.id, formats: $0.formats, added: $0.added) })
        }
    }

    /// One line for the summary.
    var summary: String {
        guard !groups.isEmpty else { return message ?? "No unresolved duplicates." }
        let books = deletedCount == 1 ? "1 book" : "\(deletedCount) books"
        let sets = groups.count == 1 ? "1 group" : "\(groups.count) groups"
        return "“\(strategy.title)” would delete \(books) in \(sets) and keep one copy of each."
    }
}

/// The admin panel: server facts, library refresh, tasks, background jobs and duplicates.
@MainActor
@Observable
final class AdminModel {
    struct Counts: Equatable {
        var serverBooks: Int?
        var localBooks = 0
        var authors = 0
        var series = 0
        var tags = 0
        var shelves = 0
    }

    private(set) var counts = Counts()
    private(set) var refreshMessages: [String] = []
    private(set) var refreshResult: String?
    private(set) var isRefreshingLibrary = false
    private(set) var tasks: [ServerTask] = []
    private(set) var convertStatus: BackgroundJobStatus?
    private(set) var fixerStatus: BackgroundJobStatus?
    /// The job status routes that failed on the last load. CWA 4.0.6 answers 500 on
    /// `/convert-library-status` on a freshly set-up server (docs/COMPATIBILITY.md); the row then
    /// says the status was not reported instead of the screen failing.
    private(set) var convertStatusFailed = false
    private(set) var fixerStatusFailed = false
    private(set) var duplicateStatus: DuplicateStatus?
    private(set) var duplicateGroups: [DuplicateGroup] = []
    private(set) var hasLoadedGroups = false
    private(set) var scanMessage: String?
    /// The server task of the scan this screen started (from the trigger's answer).
    private(set) var scanTaskID: String?
    private(set) var preview: DuplicatePreviewModel?
    private(set) var isPreviewing = false
    private(set) var dismissed: [DismissedDuplicates.Entry] = []
    /// The last failure, shown under the section it came from.
    private(set) var error: String?

    let service: AdminService
    private let store: LibraryStore
    private let dismissals: DismissedDuplicates

    init(service: AdminService, store: LibraryStore, defaults: UserDefaults) {
        self.service = service
        self.store = store
        dismissals = DismissedDuplicates(defaults: defaults)
        dismissed = dismissals.entries
    }

    /// Loads the overview (counts, status lines). Failures of one part do not hide the others.
    func load() async {
        counts = localCounts()
        counts.serverBooks = try? await service.serverBookCount()
        refreshMessages = (try? await service.refreshMessages()) ?? []
        convertStatus = try? await service.convertStatus()
        convertStatusFailed = convertStatus == nil
        fixerStatus = try? await service.fixerStatus()
        fixerStatusFailed = fixerStatus == nil
        await loadDuplicateStatus()
        await loadTasks()
    }

    func localCounts() -> Counts {
        func count(_ kind: FacetKind) -> Int { ((try? store.facetValues(kind)) ?? []).count }
        var query = BookQuery()
        query.filter.archived = .include
        return Counts(localBooks: ((try? store.bookIDs(matching: query)) ?? []).count, authors: count(.author),
                      series: count(.series), tags: count(.tag), shelves: ((try? store.shelves()) ?? []).count)
    }

    func loadTasks() async {
        do {
            tasks = try await service.tasks().sorted { ($0.startTime ?? "") > ($1.startTime ?? "") }
        } catch {
            self.error = AppModel.message(for: error)
        }
    }

    /// Whether a task or job is still going (the screens poll faster then).
    var hasActiveWork: Bool {
        tasks.contains { $0.state == .running || $0.state == .waiting }
            || convertStatus?.isRunning == true || fixerStatus?.isRunning == true
    }

    func refreshLibrary() async {
        isRefreshingLibrary = true
        defer { isRefreshingLibrary = false }
        do {
            let message = try await service.refreshLibrary()
            refreshResult = message.isEmpty ? "Library refresh started." : message
            refreshMessages = (try? await service.refreshMessages()) ?? refreshMessages
        } catch {
            refreshResult = "Refresh failed: \(AppModel.message(for: error))"
        }
    }

    // MARK: - Duplicates

    func loadDuplicateStatus() async {
        do {
            duplicateStatus = try await service.duplicateStatus()
        } catch {
            self.error = AppModel.message(for: error)
        }
    }

    func loadDuplicateGroups() async {
        do {
            duplicateGroups = try await service.duplicateGroups()
            hasLoadedGroups = true
        } catch {
            self.error = AppModel.message(for: error)
        }
    }

    func scan() async {
        do {
            switch try await service.scan() {
            case .queued(let taskID):
                scanTaskID = taskID
                scanMessage = "Scan started. Results appear when the task finishes."
            case .completed(let count): scanMessage = "Scan finished: \(count) \(count == 1 ? "group" : "groups")."
            case .blocked(let reason): scanMessage = reason
            }
        } catch {
            scanMessage = "The scan did not start: \(AppModel.message(for: error))"
        }
        await loadTasks()
    }

    /// Waits for the scan task, then reloads the status and groups. The task is followed by the
    /// id the trigger answered with: its name on the task list is in the account's language
    /// ("Duplicate scan", "Duplikatsuche"). Only an answer without an id falls back to the English name.
    func followScan(poll: Duration = .seconds(2), limit: Int = 60) async {
        for _ in 0..<limit {
            await loadTasks()
            let scanning = tasks.contains { task in
                let isScan = scanTaskID.map { task.id == $0 } ?? task.message.localizedCaseInsensitiveContains("duplicate scan")
                return isScan && (task.state == .running || task.state == .waiting)
            }
            if !scanning { break }
            try? await Task.sleep(for: poll)
        }
        await loadDuplicateStatus()
        await loadDuplicateGroups()
    }

    func dismiss(_ group: DuplicateGroup) async {
        do {
            try await service.dismiss(group.hash)
            dismissals.add(group)
            dismissed = dismissals.entries
            duplicateGroups.removeAll { $0.hash == group.hash }
            preview = nil
            await loadDuplicateStatus()
        } catch {
            self.error = "Not dismissed: \(AppModel.message(for: error))"
        }
    }

    func restore(_ entry: DismissedDuplicates.Entry) async {
        do {
            try await service.undismiss(entry.hash)
            dismissals.remove(entry.hash)
            dismissed = dismissals.entries
            preview = nil
            await loadDuplicateStatus()
            await loadDuplicateGroups()
        } catch {
            self.error = "Not restored: \(AppModel.message(for: error))"
        }
    }

    /// Asks the server what a strategy would do. Nothing is deleted.
    func previewResolution(_ strategy: DuplicateStrategy) async {
        isPreviewing = true
        defer { isPreviewing = false }
        do {
            let result = try await service.preview(strategy)
            if !hasLoadedGroups { await loadDuplicateGroups() }
            preview = DuplicatePreviewModel(strategy: strategy, preview: result, known: duplicateGroups)
        } catch {
            self.error = "No preview: \(AppModel.message(for: error))"
        }
    }

    func clearError() { error = nil }
}
