import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import Colophon

@Suite("admin panel")
@MainActor
struct AdminModelTests {
    nonisolated static let group = DuplicateGroup(hash: "abc123ef", title: "Dracula", author: "Bram Stoker", books: [
        DuplicateGroup.Book(id: 40, title: "Dracula", authors: "Bram Stoker", added: "2026-12-01 10:00", formats: ["EPUB"]),
        DuplicateGroup.Book(id: 41, title: "Dracula", authors: "Bram Stoker", added: "2026-12-02 10:00", formats: ["EPUB", "PDF"]),
    ])

    nonisolated static let preview = DuplicateResolutionPreview(entries: [
        .init(groupHash: "abc123ef", title: "Dracula", author: "Bram Stoker", keptBookID: 41, keptFormats: [], keptAdded: nil,
              removed: [.init(id: 40, formats: [], added: nil)]),
    ], keptCount: 1, deletedCount: 1, message: nil, errors: [])

    final class Calls: @unchecked Sendable {
        let lock = NSLock()
        var log: [String] = []
        func add(_ entry: String) { lock.withLock { log.append(entry) } }
        var all: [String] { lock.withLock { log } }
    }

    func model(_ calls: Calls, scan: DuplicateScanResult = .queued(taskID: "t"), convertFails: Bool = false) throws -> (AdminModel, UserDefaults) {
        let defaults = try #require(UserDefaults(suiteName: "admin-tests-\(UUID().uuidString)"))
        let service = AdminService(
            serverBookCount: { 34 },
            refreshLibrary: { calls.add("refresh"); return "Library refresh started" },
            refreshMessages: { ["Imported 0 books"] },
            tasks: { [ServerTask(id: "1", user: "admin", message: "Duplicate scan", bookID: nil, state: .finished, error: nil,
                                 startTime: "2026-12-09 08:00", progress: 1, runtime: "0s")] },
            convertStatus: {
                if convertFails { throw CWAError.server(status: 500, message: nil) }
                return BackgroundJobStatus(status: "", current: 0, total: 0)
            },
            fixerStatus: { BackgroundJobStatus(status: "Fixing", current: 2, total: 5) },
            duplicateStatus: { DuplicateStatus(enabled: true, count: 1, needsFullScan: false, isStale: false, samples: []) },
            duplicateGroups: { [Self.group] },
            scan: { calls.add("scan"); return scan },
            dismiss: { calls.add("dismiss \($0)") },
            undismiss: { calls.add("undismiss \($0)") },
            preview: { calls.add("preview \($0.rawValue)"); return Self.preview }
        )
        let store = try LibraryStore.inMemory()
        try store.upsertBooks((1...3).map { id in
            BookInput(id: id, uuid: "u\(id)", title: "Book \(id)", titleSort: "Book \(id)", authors: ["Author \(id)"],
                      authorSort: "Author \(id)", dateAdded: Date(timeIntervalSince1970: TimeInterval(1_790_000_000 + id)))
        })
        return (AdminModel(service: service, store: store, defaults: defaults), defaults)
    }

    @Test func overviewLoadsEveryPart() async throws {
        let (model, _) = try model(Calls())
        await model.load()
        #expect(model.counts.serverBooks == 34)
        #expect(model.counts.localBooks == 3)
        #expect(model.refreshMessages == ["Imported 0 books"])
        #expect(model.duplicateStatus?.count == 1)
        #expect(model.tasks.count == 1)
        #expect(model.hasActiveWork, "the EPUB fixer is running")
    }

    /// CWA 4.0.6 answers 500 on `/convert-library-status` (docs/COMPATIBILITY.md): that row says
    /// so, and every other part of the overview still loads.
    @Test func aFailingJobStatusIsReportedAndTheRestLoads() async throws {
        let (model, _) = try model(Calls(), convertFails: true)
        await model.load()
        #expect(model.convertStatus == nil)
        #expect(model.convertStatusFailed)
        #expect(!model.fixerStatusFailed && model.fixerStatus != nil)
        #expect(model.counts.serverBooks == 34 && model.tasks.count == 1 && model.duplicateStatus?.count == 1)
        #expect(model.error == nil, "one job's status is not a screen error")
    }

    @Test func libraryRefreshReportsTheServerMessage() async throws {
        let calls = Calls()
        let (model, _) = try model(calls)
        await model.refreshLibrary()
        #expect(model.refreshResult == "Library refresh started")
        #expect(calls.all == ["refresh"])
    }

    @Test func aBlockedScanSaysWhy() async throws {
        let (model, _) = try model(Calls(), scan: .blocked("Import is in progress."))
        await model.scan()
        #expect(model.scanMessage == "Import is in progress.")
    }

    @Test func dismissedGroupsAreRememberedForRestore() async throws {
        let calls = Calls()
        let (model, defaults) = try model(calls)
        await model.loadDuplicateGroups()
        await model.dismiss(Self.group)
        #expect(model.duplicateGroups.isEmpty)
        #expect(model.dismissed.map(\.hash) == ["abc123ef"])
        #expect(DismissedDuplicates(defaults: defaults).entries.map(\.title) == ["Dracula"])
        await model.restore(model.dismissed[0])
        #expect(model.dismissed.isEmpty)
        #expect(model.duplicateGroups.map(\.hash) == ["abc123ef"])
        #expect(calls.all == ["dismiss abc123ef", "undismiss abc123ef"])
    }

    @Test func previewIsReadOnlyAndReadable() async throws {
        let calls = Calls()
        let (model, _) = try model(calls)
        await model.previewResolution(.newest)
        let preview = try #require(model.preview)
        #expect(calls.all == ["preview newest"], "no other server call: nothing is executed")
        #expect(preview.groups.count == 1)
        #expect(preview.groups[0].kept.id == 41)
        #expect(preview.groups[0].kept.formats == ["EPUB", "PDF"], "facts filled in from the duplicates page")
        #expect(preview.groups[0].deleted.map(\.id) == [40])
        #expect(preview.groups[0].deleted[0].added == "2026-12-01 10:00")
        #expect(preview.summary == "“Keep the Newest” would delete 1 book in 1 group and keep one copy of each.")
    }

    @Test func anEmptyPreviewExplains() {
        let empty = DuplicatePreviewModel(strategy: .oldest, preview: DuplicateResolutionPreview(entries: [], keptCount: 0, deletedCount: 0,
                                                                                                 message: "No unresolved duplicates found", errors: []),
                                          known: [])
        #expect(empty.groups.isEmpty)
        #expect(empty.summary == "No unresolved duplicates found")
    }
}
