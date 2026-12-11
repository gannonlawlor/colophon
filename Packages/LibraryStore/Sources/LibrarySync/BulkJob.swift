import CWAClient
import Foundation
import LibraryStore
import os

// MARK: - Actions

/// A change applied to many books, one book at a time.
public enum BulkAction: Sendable, Hashable, Codable {
    case addTags([String])
    case removeTags([String])
    /// Sets the series; with `numberFrom`, numbers the books in selection order from it.
    case setSeries(String, numberFrom: Double?)
    case setAuthor(String)
    case setPublisher(String)
    case setLanguage(String)
    case addToShelf(serverID: Int, name: String)
    case removeFromShelf(serverID: Int, name: String)
    case setRead(Bool)
    case setArchived(Bool)
    /// E-mails each book to the account's e-reader (the server queues one task per book).
    case sendToEReader

    /// "Add tag “Gothic”", for titles and summaries.
    public var title: String {
        func quoted(_ names: [String]) -> String { names.map { "“\($0)”" }.joined(separator: ", ") }
        switch self {
        case .addTags(let tags): return tags.count == 1 ? "Add tag \(quoted(tags))" : "Add tags \(quoted(tags))"
        case .removeTags(let tags): return tags.count == 1 ? "Remove tag \(quoted(tags))" : "Remove tags \(quoted(tags))"
        case .setSeries(let name, let from):
            return from.map { "Set series “\(name)”, numbered from \(SeriesIndexValue.text($0))" } ?? "Set series “\(name)”"
        case .setAuthor(let name): return "Set author “\(name)”"
        case .setPublisher(let name): return "Set publisher “\(name)”"
        case .setLanguage(let name): return "Set language “\(name)”"
        case .addToShelf(_, let name): return "Add to “\(name)”"
        case .removeFromShelf(_, let name): return "Remove from “\(name)”"
        case .setRead(let read): return read ? "Mark as read" : "Mark as unread"
        case .setArchived(let archived): return archived ? "Archive" : "Unarchive"
        case .sendToEReader: return "Send to e-reader"
        }
    }

    /// The case name only, for logs: the values (tags, names, shelves) are library content and
    /// `title` quotes them.
    public var logName: String {
        switch self {
        case .addTags: "addTags"
        case .removeTags: "removeTags"
        case .setSeries: "setSeries"
        case .setAuthor: "setAuthor"
        case .setPublisher: "setPublisher"
        case .setLanguage: "setLanguage"
        case .addToShelf: "addToShelf"
        case .removeFromShelf: "removeFromShelf"
        case .setRead(let read): read ? "markRead" : "markUnread"
        case .setArchived(let archived): archived ? "archive" : "unarchive"
        case .sendToEReader: "sendToEReader"
        }
    }

    /// Changes metadata (through the save pipeline) rather than a flag or a shelf.
    public var isMetadata: Bool {
        switch self {
        case .addTags, .removeTags, .setSeries, .setAuthor, .setPublisher, .setLanguage: true
        default: false
        }
    }

    /// Books handled at once. Shelf changes go one at a time: each is verified by re-reading the
    /// whole shelf, and parallel verifications could store each other's stale view.
    public var concurrency: Int {
        switch self {
        case .addToShelf, .removeFromShelf, .sendToEReader: 1
        default: 2
        }
    }

    /// The metadata this action asks for, applied to `metadata` (the book's position in the
    /// selection numbers a series). `nil` for actions that are not metadata.
    public func edited(_ metadata: BookMetadata, position: Int) -> BookMetadata? {
        var value = metadata
        switch self {
        case .addTags(let tags):
            for tag in tags where !value.tags.contains(where: { $0.lowercased() == tag.lowercased() }) {
                value.tags.append(tag)
            }
        case .removeTags(let tags):
            let lowered = Set(tags.map { $0.lowercased() })
            value.tags.removeAll { lowered.contains($0.lowercased()) }
        case .setSeries(let name, let from):
            value.series = name
            if let from {
                value.seriesIndex = from + Double(position)
            } else if metadata.series?.lowercased() != name.lowercased() {
                value.seriesIndex = metadata.seriesIndex ?? 1
            }
        case .setAuthor(let name):
            value.authors = [name]
        case .setPublisher(let name):
            value.publisher = name
        case .setLanguage(let name):
            value.languages = [name]
        default:
            return nil
        }
        return value
    }
}

// MARK: - Outcomes and the job record

/// What happened to one book.
public enum BulkOutcome: Sendable, Hashable, Codable {
    case succeeded
    /// The book already had the value; nothing was sent.
    case unchanged
    /// Not attempted because it would have damaged data (the reason says how).
    case refused(String)
    /// Attempted and not done; the server's message.
    case failed(String)

    public var isProblem: Bool {
        switch self {
        case .succeeded, .unchanged: false
        case .refused, .failed: true
        }
    }
}

/// A bulk job and its results so far, journaled to disk after every book so a job survives the
/// screen closing and the app being killed (the next launch reports what completed).
public struct BulkJobRecord: Sendable, Hashable, Codable, Identifiable {
    public enum State: String, Sendable, Codable {
        case running, finished, cancelled
        /// The app stopped while the job was running (found running at the next launch).
        case interrupted
    }

    public var id: UUID
    public var action: BulkAction
    /// In selection order.
    public var bookIDs: [Int]
    public var titles: [Int: String]
    public var outcomes: [Int: BulkOutcome]
    public var state: State
    public var startedAt: Date
    public var finishedAt: Date?
    /// Set once the user has seen the summary.
    public var acknowledged: Bool

    public init(id: UUID = UUID(), action: BulkAction, bookIDs: [Int], titles: [Int: String] = [:], startedAt: Date = Date()) {
        self.id = id
        self.action = action
        self.bookIDs = bookIDs
        self.titles = titles
        self.outcomes = [:]
        self.state = .running
        self.startedAt = startedAt
        self.acknowledged = false
    }

    public var completed: Int { outcomes.count }
    public var succeeded: [Int] { bookIDs.filter { outcomes[$0] == .succeeded } }
    public var unchanged: [Int] { bookIDs.filter { outcomes[$0] == .unchanged } }
    public var refused: [(Int, String)] { bookIDs.compactMap { id in if case .refused(let m) = outcomes[id] { (id, m) } else { nil } } }
    public var failed: [(Int, String)] { bookIDs.compactMap { id in if case .failed(let m) = outcomes[id] { (id, m) } else { nil } } }
    /// Books never attempted (cancelled or interrupted).
    public var notAttempted: [Int] { bookIDs.filter { outcomes[$0] == nil } }

    /// "10 changed · 2 already set · 1 refused · 1 failed · 3 not done"
    public var summary: String {
        var parts: [String] = []
        parts.append("\(succeeded.count) changed")
        if !unchanged.isEmpty { parts.append("\(unchanged.count) already set") }
        if !refused.isEmpty { parts.append("\(refused.count) refused") }
        if !failed.isEmpty { parts.append("\(failed.count) failed") }
        if !notAttempted.isEmpty, state != .running { parts.append("\(notAttempted.count) not done") }
        return parts.joined(separator: " · ")
    }

    public var duration: TimeInterval? { finishedAt.map { $0.timeIntervalSince(startedAt) } }
}

// MARK: - Journal

/// Bulk job records as JSON files, one per job (written atomically after every book).
public struct BulkJobJournal: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    public func save(_ record: BulkJobRecord) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(record).write(to: url(record.id), options: .atomic)
    }

    /// Every stored job, newest first. Jobs still marked running belong to a process that has
    /// gone (call this at launch only) and come back as interrupted.
    public func loadAll(markingRunningAsInterrupted: Bool = true) -> [BulkJobRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var records: [BulkJobRecord] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file), var record = try? decoder.decode(BulkJobRecord.self, from: data) else { continue }
            if markingRunningAsInterrupted, record.state == .running {
                record.state = .interrupted
                try? save(record)
            }
            records.append(record)
        }
        return records.sorted { $0.startedAt > $1.startedAt }
    }

    public func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(id))
    }

    /// Forgets every job (sign-out): records name the books and the tags, series or shelves chosen.
    public func deleteAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" { try? FileManager.default.removeItem(at: file) }
    }

    /// Keeps the newest `count` acknowledged jobs.
    public func prune(keeping count: Int = 20) {
        let acknowledged = loadAll(markingRunningAsInterrupted: false).filter { $0.acknowledged && $0.state != .running }
        for record in acknowledged.dropFirst(count) { delete(record.id) }
    }
}

// MARK: - Runner

/// Runs a bulk job: books in selection order, `concurrency` at a time, every book through
/// `operation`, continuing past failures. Cancelling stops starting new books; books already
/// being written finish (a write is never abandoned halfway). The record is journaled after
/// every book and handed to `progress`.
public actor BulkJobRunner {
    public typealias Operation = @Sendable (_ bookID: Int, _ position: Int) async -> BulkOutcome

    private var cancelled: Set<UUID> = []
    private let journal: BulkJobJournal?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "BulkJob")

    public init(journal: BulkJobJournal?) {
        self.journal = journal
    }

    public func cancel(_ id: UUID) {
        cancelled.insert(id)
    }

    /// - Parameter gate: awaited before each book is started; it returns when the job may go on
    ///   (the app holds it while the server is unavailable, so a job pauses instead of failing
    ///   every remaining book). Cancelling while it waits is honoured when it returns.
    public func run(_ start: BulkJobRecord, concurrency: Int, now: @Sendable () -> Date = Date.init,
                    gate: (@Sendable () async -> Void)? = nil,
                    operation: @escaping Operation,
                    progress: @escaping @Sendable (BulkJobRecord) -> Void = { _ in }) async -> BulkJobRecord {
        var record = start
        record.state = .running
        persist(record)
        progress(record)
        let pending = record.bookIDs.enumerated().filter { record.outcomes[$0.element] == nil }
        var next = 0
        await withTaskGroup(of: (Int, BulkOutcome).self) { group in
            var running = 0
            while true {
                while running < max(1, concurrency), next < pending.count, !cancelled.contains(record.id) {
                    if let gate {
                        await gate()
                        if cancelled.contains(record.id) { break }
                    }
                    let (position, bookID) = pending[next]
                    next += 1
                    running += 1
                    group.addTask { (bookID, await operation(bookID, position)) }
                }
                guard running > 0, let (bookID, outcome) = await group.next() else { break }
                running -= 1
                record.outcomes[bookID] = outcome
                persist(record)
                progress(record)
            }
        }
        record.state = cancelled.contains(record.id) && !record.notAttempted.isEmpty ? .cancelled : .finished
        record.finishedAt = now()
        cancelled.remove(record.id)
        persist(record)
        progress(record)
        if let duration = record.duration, record.completed > 0 {
            logger.info("Bulk job \(record.action.logName, privacy: .public): \(record.completed) books in \(duration, format: .fixed(precision: 1)) s (\(Double(record.completed) / max(duration, 0.001), format: .fixed(precision: 2)) books/s)")
        }
        return record
    }

    private func persist(_ record: BulkJobRecord) {
        do { try journal?.save(record) } catch {
            logger.error("Could not journal bulk job: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
    }
}

// MARK: - Per-book metadata changes

extension BookEditor {
    /// Problems that make the pipeline refuse a change (renames of other entries, separators
    /// inside names, unsafe markup), by field; empty when the change is safe to send.
    public func preflight(edited: BookMetadata, current: BookMetadata) -> [EditableField: String] {
        let known = knownNames()
        var problems: [EditableField: String] = [:]
        for field in EditableField.changes(from: current, to: edited) {
            if let problem = Self.validate(field, edited: edited, current: current, known: known) { problems[field] = problem }
        }
        return problems
    }

    /// The server's current state of a book without the edit form (cheaper than `load`).
    public func snapshot(bookID: Int, titleHints: [String]) async throws -> BookSnapshot {
        try await remote.snapshot(bookID: bookID, titleHints: titleHints, includeForm: false)
    }

    /// One book of a bulk metadata job: a fresh base, the action applied to it, a preflight
    /// (refused when the change would damage data), then the verified save pipeline.
    public func bulkEdit(_ action: BulkAction, bookID: Int, position: Int, titleHints: [String]) async -> BulkOutcome {
        let base: BookMetadata
        do {
            base = try await snapshot(bookID: bookID, titleHints: titleHints).metadata
        } catch {
            return .failed(Self.message(for: error))
        }
        guard let edited = action.edited(base, position: position) else { return .failed("Not a metadata change.") }
        let changes = EditableField.changes(from: base, to: edited)
        if changes.isEmpty { return .unchanged }
        let problems = preflight(edited: edited, current: base)
        if !problems.isEmpty {
            return .refused(problems.sorted { $0.key < $1.key }.map(\.value).joined(separator: " "))
        }
        let report = await save(bookID: bookID, base: base, edited: edited)
        let failures = report.fields.compactMap { field, state -> String? in
            if case .failed(let message) = state { "\(field): \(message)" } else { nil }
        }
        if !failures.isEmpty { return .failed(failures.sorted().joined(separator: " ")) }
        if !report.unexpectedChanges.isEmpty {
            return .failed("Saved, but the server also changed: " + report.unexpectedChanges.map(\.description).joined(separator: "; "))
        }
        return .succeeded
    }
}
