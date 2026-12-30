import Foundation
import SwiftSoup

// CWA's own admin routes (API_NOTES §12): library refresh, background job status and the
// duplicate finder. Everything here reads or changes only CWA's bookkeeping, never a book,
// with one deliberate omission: `POST /duplicates/execute-resolution` deletes books in every
// group the admin has not dismissed, all at once, so the client does not expose it (preview only).
// `GET /cwa-convert-library-start` and `/cwa-epub-fixer-start` start library-wide jobs on a GET
// and are never called.

/// `GET /duplicates/status`.
public struct DuplicateStatus: Sendable, Equatable {
    public struct Sample: Sendable, Equatable {
        public var hash: String
        public var title: String
        public var author: String
        public var count: Int

        public init(hash: String, title: String, author: String, count: Int) {
            self.hash = hash; self.title = title; self.author = author; self.count = count
        }
    }

    public var enabled: Bool
    /// Unresolved groups this account has not dismissed.
    public var count: Int
    /// The index needs the admin to start a full scan.
    public var needsFullScan: Bool
    /// The cached result is older than the library.
    public var isStale: Bool
    /// Up to three groups.
    public var samples: [Sample]

    public init(enabled: Bool, count: Int, needsFullScan: Bool, isStale: Bool, samples: [Sample]) {
        self.enabled = enabled; self.count = count; self.needsFullScan = needsFullScan; self.isStale = isStale; self.samples = samples
    }
}

/// One group on `/duplicates` (books the server considers the same title and author).
public struct DuplicateGroup: Sendable, Equatable, Identifiable {
    public struct Book: Sendable, Equatable, Identifiable {
        public var id: Int
        public var title: String
        public var authors: String
        /// As the page prints it ("2026-12-09 08:29").
        public var added: String?
        public var formats: [String]

        public init(id: Int, title: String, authors: String, added: String?, formats: [String]) {
            self.id = id; self.title = title; self.authors = authors; self.added = added; self.formats = formats
        }
    }

    public init(hash: String, title: String, author: String, books: [Book]) {
        self.hash = hash; self.title = title; self.author = author; self.books = books
    }

    public var hash: String
    public var title: String
    public var author: String
    public var books: [Book]
    public var id: String { hash }
}

/// Resolution strategies the server offers (`validate_resolution_strategy`).
public enum DuplicateStrategy: String, Sendable, CaseIterable, Identifiable {
    case newest, oldest, merge
    case highestQualityFormat = "highest_quality_format"
    case mostMetadata = "most_metadata"
    case largestFileSize = "largest_file_size"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .newest: "Keep the Newest"
        case .oldest: "Keep the Oldest"
        case .merge: "Merge Formats into One"
        case .highestQualityFormat: "Keep the Best Format"
        case .mostMetadata: "Keep the Most Complete Metadata"
        case .largestFileSize: "Keep the Largest File"
        }
    }
}

/// `POST /duplicates/preview-resolution`: what the server would do (dry run). It covers every
/// group the account has not dismissed.
public struct DuplicateResolutionPreview: Sendable, Equatable {
    public struct Entry: Sendable, Equatable, Identifiable {
        public struct Removed: Sendable, Equatable {
            public var id: Int
            public var formats: [String]
            public var added: String?

            public init(id: Int, formats: [String], added: String?) {
                self.id = id; self.formats = formats; self.added = added
            }
        }

        public init(groupHash: String, title: String, author: String, keptBookID: Int, keptFormats: [String], keptAdded: String?, removed: [Removed]) {
            self.groupHash = groupHash; self.title = title; self.author = author; self.keptBookID = keptBookID
            self.keptFormats = keptFormats; self.keptAdded = keptAdded; self.removed = removed
        }

        public var groupHash: String
        public var title: String
        public var author: String
        public var keptBookID: Int
        public var keptFormats: [String]
        public var keptAdded: String?
        public var removed: [Removed]
        public var id: String { groupHash }
    }

    public var entries: [Entry]
    public var keptCount: Int
    public var deletedCount: Int
    /// "No unresolved duplicates found", when given.
    public var message: String?
    public var errors: [String]

    public init(entries: [Entry], keptCount: Int, deletedCount: Int, message: String?, errors: [String]) {
        self.entries = entries; self.keptCount = keptCount; self.deletedCount = deletedCount; self.message = message; self.errors = errors
    }
}

/// What a scan request did.
public enum DuplicateScanResult: Sendable, Equatable {
    /// Queued as a server task.
    case queued(taskID: String?)
    /// Ran at once (the server's fallback); the new group count.
    case completed(count: Int)
    /// Refused, with the server's reason (an import is running).
    case blocked(String)
}

/// A CWA background job's progress (`/convert-library-status`, `/epub-fixer-status`).
public struct BackgroundJobStatus: Sendable, Equatable {
    /// The server's status line; empty when idle.
    public var status: String
    public var current: Int
    public var total: Int

    public init(status: String, current: Int, total: Int) {
        self.status = status; self.current = current; self.total = total
    }

    public var isRunning: Bool { total > 0 && current < total }
}

extension CWAClient {
    // MARK: - Library refresh

    /// `POST /cwa-library-refresh`: imports books waiting in the ingest folder. The editor may
    /// call it too. Returns the server's message.
    public func refreshLibrary() async throws -> String {
        if usesJSONAPI { return try await apiRefreshLibrary() }
        let response = try await session.send(HTTPRequest(method: .post, path: "/cwa-library-refresh", expects: .json, headers: Self.xhrHeaders))
        return try AdminParser().message(response.body)
    }

    /// `GET /cwa-library-refresh/messages`: what the last refreshes reported.
    public func libraryRefreshMessages() async throws -> [String] {
        let response = try await session.send(HTTPRequest(path: usesJSONAPI ? "/api/v1/cwa/library-refresh/status" : "/cwa-library-refresh/messages", expects: .json))
        return try AdminParser().messages(response.body)
    }

    // MARK: - Background jobs

    public func convertLibraryStatus() async throws -> BackgroundJobStatus {
        if usesJSONAPI { return try await apiJobStatus("/cwa/convert-library/status") }
        let response = try await session.send(HTTPRequest(path: "/convert-library-status", expects: .any))
        return try AdminParser().jobStatus(response.body)
    }

    public func epubFixerStatus() async throws -> BackgroundJobStatus {
        if usesJSONAPI { return try await apiJobStatus("/cwa/epub-fixer/status") }
        let response = try await session.send(HTTPRequest(path: "/epub-fixer-status", expects: .any))
        return try AdminParser().jobStatus(response.body)
    }

    // MARK: - Duplicates

    public func duplicateStatus() async throws -> DuplicateStatus {
        if usesJSONAPI { return try await apiDuplicateStatus() }
        let response = try await session.send(HTTPRequest(path: "/duplicates/status", expects: .json))
        return try AdminParser().duplicateStatus(response.body)
    }

    /// Every group on the duplicates page (dismissed groups are not listed).
    public func duplicateGroups() async throws -> [DuplicateGroup] {
        if usesJSONAPI { return try await apiDuplicateGroups() }
        let response = try await session.send(HTTPRequest(path: "/duplicates", expects: .html))
        return try AdminParser().duplicateGroups(response.bodyText)
    }

    /// `POST /duplicates/trigger-scan` (CSRF-exempt): queues a full scan.
    public func triggerDuplicateScan() async throws -> DuplicateScanResult {
        if usesJSONAPI { return try await apiTriggerDuplicateScan() }
        do {
            let response = try await session.send(HTTPRequest(method: .post, path: "/duplicates/trigger-scan", expects: .json, headers: Self.xhrHeaders))
            return try AdminParser().scanResult(response.body)
        } catch CWAError.server(let status, let message) where status == 409 {
            return .blocked(message.flatMap { $0.isEmpty ? nil : $0 } ?? "An import is in progress. Scan again when it has finished.")
        }
    }

    /// Hides a group for this account. Returns the new count.
    @discardableResult
    public func dismissDuplicateGroup(_ hash: String) async throws -> Int? {
        try await duplicateGroupAction("dismiss", hash)
    }

    /// Shows a dismissed group again. Returns the new count.
    @discardableResult
    public func undismissDuplicateGroup(_ hash: String) async throws -> Int? {
        try await duplicateGroupAction("undismiss", hash)
    }

    private func duplicateGroupAction(_ action: String, _ hash: String) async throws -> Int? {
        guard hash.range(of: "^[0-9a-fA-F]{8,64}$", options: .regularExpression) != nil else {
            throw CWAError.rejected("Not a duplicate group id.")
        }
        if usesJSONAPI { return try await apiSetDuplicateGroup(hash, dismissed: action == "dismiss") }
        let response = try await session.send(HTTPRequest(method: .post, path: "/duplicates/\(action)/\(hash)", expects: .json, headers: Self.xhrHeaders))
        return try AdminParser().groupActionCount(response.body)
    }

    /// The server's dry run of a resolution strategy (admin). Nothing is deleted.
    public func previewDuplicateResolution(_ strategy: DuplicateStrategy) async throws -> DuplicateResolutionPreview {
        if usesJSONAPI { return try await apiPreviewDuplicateResolution(strategy) }
        let body = try JSONSerialization.data(withJSONObject: ["strategy": strategy.rawValue])
        let response = try await session.send(HTTPRequest(method: .post, path: "/duplicates/preview-resolution",
                                                          body: .json(body), expects: .json, headers: Self.xhrHeaders,
                                                          replaysAfterRelogin: true))
        return try AdminParser().resolutionPreview(response.body)
    }
}

/// Parsers for the admin routes; pure and fixture-tested.
public struct AdminParser: Sendable {
    public init() {}

    func message(_ data: Data) throws -> String {
        let object = try JSONObject.decode(data, context: "library refresh")
        return object.string("message") ?? object.string("error") ?? ""
    }

    public func messages(_ data: Data) throws -> [String] {
        let object = try JSONObject.decode(data, context: "library refresh messages")
        guard let list = object.raw["messages"] as? [Any] else { return [] }
        return list.compactMap { item in
            if let text = item as? String { return text }
            if let entry = item as? [String: Any] { return (entry["message"] ?? entry["text"]) as? String }
            return nil
        }
    }

    public func jobStatus(_ data: Data) throws -> BackgroundJobStatus {
        let object = try JSONObject.decode(data, context: "job status")
        let progress = object.object("progress")
        return BackgroundJobStatus(status: object.string("status") ?? "", current: progress?.int("current") ?? 0,
                                   total: progress?.int("total") ?? 0)
    }

    public func duplicateStatus(_ data: Data) throws -> DuplicateStatus {
        let object = try JSONObject.decode(data, context: "duplicate status")
        let samples = (object.objects("preview") ?? []).compactMap { sample -> DuplicateStatus.Sample? in
            guard let hash = sample.string("hash") ?? sample.string("group_hash") else { return nil }
            return DuplicateStatus.Sample(hash: hash, title: sample.string("title") ?? "", author: sample.string("author") ?? "",
                                          count: sample.int("count") ?? 0)
        }
        return DuplicateStatus(enabled: object.bool("enabled") ?? true, count: object.int("count") ?? 0,
                               needsFullScan: object.bool("needs_full_scan") ?? false, isStale: object.bool("stale") ?? false,
                               samples: samples)
    }

    public func duplicateGroups(_ html: String) throws -> [DuplicateGroup] {
        let document = try SwiftSoup.parse(html)
        return try document.select("div.duplicate-group[data-group-hash]").array().map { group in
            let hash = try group.attr("data-group-hash")
            let title = try group.select(".duplicate-title").first()?.text() ?? ""
            var author = try group.select(".duplicate-author").first()?.text() ?? ""
            if author.hasPrefix("by ") { author.removeFirst(3) }
            let books = try group.select("div.book-item[data-book-id]").array().compactMap { item -> DuplicateGroup.Book? in
                guard let id = Int(try item.attr("data-book-id")) else { return nil }
                let checkbox = try item.select("input.book-checkbox").first()
                var meta: [String: String] = [:]
                for line in try item.select(".book-meta > div").array() {
                    let label = try line.select("strong").first()?.text() ?? ""
                    let value = try line.text().replacingOccurrences(of: label, with: "", options: .anchored)
                    meta[label.trimmingCharacters(in: CharacterSet(charactersIn: ": "))] = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let formats = (meta["Formats"] ?? "").split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
                return DuplicateGroup.Book(
                    id: id,
                    title: try checkbox?.attr("data-title") ?? item.select(".book-title").first()?.text() ?? title,
                    authors: try checkbox?.attr("data-authors") ?? meta["Authors"] ?? author,
                    added: meta["Added"], formats: formats
                )
            }
            return DuplicateGroup(hash: hash, title: title, author: author, books: books)
        }
    }

    public func scanResult(_ data: Data) throws -> DuplicateScanResult {
        let object = try JSONObject.decode(data, context: "duplicate scan")
        if object.bool("blocked") == true || object.bool("success") == false {
            return .blocked(object.string("message") ?? object.string("error") ?? "The server did not start a scan.")
        }
        if object.bool("queued") == false, let count = object.int("count") {
            return .completed(count: count)
        }
        return .queued(taskID: object.string("task_id"))
    }

    func groupActionCount(_ data: Data) throws -> Int? {
        let object = try JSONObject.decode(data, context: "duplicate group")
        guard object.bool("success") != false else {
            throw CWAError.rejected(object.string("error") ?? "The server refused.")
        }
        return object.int("count")
    }

    public func resolutionPreview(_ data: Data) throws -> DuplicateResolutionPreview {
        let object = try JSONObject.decode(data, context: "resolution preview")
        guard object.bool("success") != false else {
            throw CWAError.rejected(object.string("error") ?? "The server could not preview a resolution.")
        }
        let entries = (object.objects("preview") ?? []).compactMap { entry -> DuplicateResolutionPreview.Entry? in
            guard let hash = entry.string("group_hash"), let kept = entry.int("kept_book_id") else { return nil }
            let removed = (entry.objects("deleted_books_info") ?? []).compactMap { info -> DuplicateResolutionPreview.Entry.Removed? in
                info.int("id").map { DuplicateResolutionPreview.Entry.Removed(id: $0, formats: info.strings("formats"), added: info.string("timestamp")) }
            }
            let ids = (entry.raw["deleted_book_ids"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? []
            let listed = Set(removed.map(\.id))
            let all = removed + ids.filter { !listed.contains($0) }.map { DuplicateResolutionPreview.Entry.Removed(id: $0, formats: [], added: nil) }
            return DuplicateResolutionPreview.Entry(
                groupHash: hash, title: entry.string("title") ?? "", author: entry.string("author") ?? "", keptBookID: kept,
                keptFormats: entry.strings("kept_book_formats"), keptAdded: entry.string("kept_book_timestamp"), removed: all
            )
        }
        let errors = (object.raw["errors"] as? [Any])?.map { "\($0)" } ?? []
        return DuplicateResolutionPreview(entries: entries, keptCount: object.int("kept_count") ?? 0,
                                          deletedCount: object.int("deleted_count") ?? 0, message: object.string("message"), errors: errors)
    }
}
