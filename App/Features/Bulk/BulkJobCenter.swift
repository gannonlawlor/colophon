import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Observation
import os
import UIKit

/// Runs bulk jobs app-wide, so a job keeps going when its screen closes, and reports results:
/// at once if the job's sheet is open, otherwise the next time the app is in the foreground.
/// Every job is journaled per book; a job the app was killed in is reported at the next launch
/// with what completed, and can be resumed.
@MainActor
@Observable
final class BulkJobCenter {
    /// The job running now (one at a time).
    private(set) var active: BulkJobRecord?
    /// The job shown in the job sheet (running or finished).
    var presented: BulkJobRecord?
    /// Finished or interrupted jobs the user has not seen yet.
    private(set) var unseen: [BulkJobRecord] = []
    /// The running job is waiting for the server to come back.
    private(set) var isPaused = false
    /// Whether the server can be reached; jobs pause (before the next book) while it cannot.
    var isServerAvailable: @MainActor () -> Bool = { true }
    /// Why writes are off for this server version (`AppModel.versionWriteBlockReason`); a job
    /// does not start while it is set. The bulk bar is disabled then too; this covers resumes.
    var writeBlockReason: @MainActor () -> String? = { nil }
    var pausePollInterval: Duration = .seconds(1)
    private var cancelRequested = false

    typealias OperationFactory = @MainActor (BulkAction) -> BulkJobRunner.Operation?

    private let runner: BulkJobRunner
    private let journal: BulkJobJournal
    private let makeOperation: OperationFactory
    private var task: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "BulkJobs")

    init(journal: BulkJobJournal, makeOperation: @escaping OperationFactory) {
        self.journal = journal
        self.runner = BulkJobRunner(journal: journal)
        self.makeOperation = makeOperation
    }

    nonisolated static func defaultJournalDirectory() -> URL {
        let base: URL
        if let group = AppConfiguration.appGroup,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            base = container.appendingPathComponent("Library/Application Support", isDirectory: true)
        } else {
            base = URL.applicationSupportDirectory
        }
        return base.appendingPathComponent("Colophon/BulkJobs", isDirectory: true)
    }

    /// Reads the journal at launch: interrupted jobs and finished jobs not yet seen.
    func loadJournal() {
        let records = journal.loadAll()
        unseen = records.filter { !$0.acknowledged && $0.state != .running }
        journal.prune()
    }

    var isRunning: Bool { active != nil }

    /// Starts a job over `bookIDs` (in selection order) and shows its sheet.
    func start(_ action: BulkAction, bookIDs: [Int], titles: [Int: String]) {
        guard active == nil, !bookIDs.isEmpty else { return }
        let record = BulkJobRecord(action: action, bookIDs: bookIDs, titles: titles)
        run(record)
    }

    /// Runs the books of `record` that were never attempted (an interrupted or cancelled job).
    func resume(_ record: BulkJobRecord) {
        guard active == nil else { return }
        unseen.removeAll { $0.id == record.id }
        var next = record
        next.acknowledged = false
        run(next)
    }

    /// A new job for the books that failed (not the refused ones: they would be refused again).
    func retryFailed(_ record: BulkJobRecord) {
        let ids = record.failed.map(\.0)
        guard !ids.isEmpty else { return }
        acknowledge(record)
        start(record.action, bookIDs: ids, titles: record.titles.filter { ids.contains($0.key) })
    }

    /// Sign-out: cancels a running job and forgets every journaled one (they name books and the
    /// tags, series or shelves chosen, and belong to the account that is going). A job still
    /// finishing writes its record once more, so the journal is cleared again when it has.
    func eraseJournal() {
        cancel()
        let running = task
        presented = nil
        unseen = []
        journal.deleteAll()
        guard let running else { return }
        Task { [weak self] in
            await running.value
            guard let self else { return }
            self.journal.deleteAll()
            self.presented = nil
            self.unseen = []
        }
    }

    func cancel() {
        guard let active else { return }
        cancelRequested = true
        Task { await runner.cancel(active.id) }
    }

    /// Returns when the next book may start: at once while the server is available, otherwise
    /// when it is back (or the job is cancelled).
    func waitWhileServerUnavailable() async {
        while !isServerAvailable(), !cancelRequested, !Task.isCancelled {
            isPaused = true
            try? await Task.sleep(for: pausePollInterval)
        }
        isPaused = false
    }

    /// The user has seen this job's result.
    func acknowledge(_ record: BulkJobRecord) {
        var seen = record
        seen.acknowledged = true
        try? journal.save(seen)
        unseen.removeAll { $0.id == record.id }
        if presented?.id == record.id, record.state != .running { presented = nil }
    }

    /// The app came to the foreground: show a result that finished while it was away.
    func showPendingReport() {
        guard presented == nil, active == nil, let next = unseen.first else { return }
        presented = next
    }

    private func run(_ record: BulkJobRecord) {
        if let reason = writeBlockReason() {
            logger.notice("Bulk job not started: \(reason, privacy: .public)")
            return
        }
        guard let operation = makeOperation(record.action) else {
            logger.error("No operation for \(record.action.logName, privacy: .public)")
            return
        }
        active = record
        presented = record
        cancelRequested = false
        let runner = self.runner
        let gate: @Sendable () async -> Void = { [weak self] in await self?.waitWhileServerUnavailable() }
        let concurrency = record.action.concurrency
        task = Task { [weak self] in
            // Keep running for a while if the app goes to the background mid-job.
            let background = UIApplication.shared.beginBackgroundTask(withName: "Bulk edit") {}
            let result = await runner.run(record, concurrency: concurrency, gate: gate, operation: operation) { progress in
                Task { @MainActor in self?.update(progress) }
            }
            self?.finish(result)
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    private func update(_ record: BulkJobRecord) {
        guard active?.id == record.id, record.state == .running else { return }
        active = record
        if presented?.id == record.id { presented = record }
    }

    private func finish(_ record: BulkJobRecord) {
        active = nil
        isPaused = false
        task = nil
        if presented?.id == record.id {
            presented = record
        } else {
            unseen.insert(record, at: 0)
        }
        if UIApplication.shared.applicationState != .active, presented?.id == record.id {
            // Seen only when the user is back: keep it for the foreground report as well.
            if !unseen.contains(where: { $0.id == record.id }) { unseen.insert(record, at: 0) }
        }
    }
}

extension BulkJobCenter {
    /// The per-book work for each action, through the verified editors.
    static func operations(app: AppModel) -> OperationFactory {
        { [weak app] action in
            guard let app, let editor = app.editor, let shelves = app.shelfEditor else { return nil }
            let store = app.store
            @Sendable func title(_ id: Int) -> [String] { ((try? store.books(ids: [id])) ?? []).map(\.title) }
            switch action {
            case .addTags, .removeTags, .setSeries, .setAuthor, .setPublisher, .setLanguage:
                return { id, position in
                    await editor.bulkEdit(action, bookID: id, position: position, titleHints: title(id))
                }
            case .setRead(let value), .setArchived(let value):
                let flag: BookFlag = if case .setRead = action { .read } else { .archived }
                return { id, _ in
                    do {
                        let change = try await editor.set(flag, to: value, bookID: id, titleHints: title(id))
                        return change == .alreadySet ? .unchanged : .succeeded
                    } catch {
                        return .failed(BookEditor.message(for: error))
                    }
                }
            case .addToShelf(let serverID, _), .removeFromShelf(let serverID, _):
                guard let shelf = (try? store.shelves())?.first(where: { $0.serverID == serverID && $0.kind == .regular }) else { return nil }
                let adding = if case .addToShelf = action { true } else { false }
                return { id, _ in
                    do {
                        let result = adding ? try await shelves.add(bookID: id, toShelf: shelf) : try await shelves.remove(bookID: id, fromShelf: shelf)
                        return result == .alreadyInState ? .unchanged : .succeeded
                    } catch {
                        return .failed(BookEditor.message(for: error))
                    }
                }
            case .sendToEReader:
                let send = app.send
                return { id, _ in
                    // Once the server has said SMTP is not set up (or the account has no address), the
                    // rest are refused without asking again, naming what is missing.
                    if let reason = await send.eReaderUnavailable(canDownload: true) { return .refused(reason.message) }
                    let record = await send.sendToEReader(bookID: id, title: title(id).first ?? "Book \(id)")
                    switch record.state {
                    case .refused(let message): return .refused(message)
                    case .failed(let message): return .failed(message)
                    default: return .succeeded
                    }
                }
            }
        }
    }
}
