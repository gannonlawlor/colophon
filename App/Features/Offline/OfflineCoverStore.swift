import CWAClient
import Foundation
import LibraryStore

/// List-size cover thumbnails kept for offline use ("Keep Covers Offline"), outside the browsing
/// cache so they are never evicted by scrolling. One file per book and cover version:
/// `<root>/<host>/<book id>-<version>.img`, where the version is the book's last modification
/// (the same version the browsing cache keys on). Excluded from backups.
final class OfflineCoverStore: @unchecked Sendable {
    let root: URL
    private let lock = NSLock()
    /// Per host: book id → (version, bytes).
    private var index: [String: [Int: (version: String, size: Int64)]] = [:]
    private var loadedHosts: Set<String> = []

    init(root: URL) {
        self.root = root
    }

    static func defaultRoot() -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("Colophon/OfflineCovers", isDirectory: true)
    }

    static func version(_ lastModified: Date?) -> String {
        lastModified.map { String(Int($0.timeIntervalSince1970)) } ?? "0"
    }

    private func directory(_ host: String) -> URL {
        root.appendingPathComponent(host.isEmpty ? "_" : host, isDirectory: true)
    }

    private func file(_ host: String, _ bookID: Int, _ version: String) -> URL {
        directory(host).appendingPathComponent("\(bookID)-\(version).img")
    }

    /// Reads a host's directory once (under the lock).
    private func loadIfNeeded(_ host: String) {
        guard !loadedHosts.contains(host) else { return }
        loadedHosts.insert(host)
        var entries: [Int: (version: String, size: Int64)] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory(host), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        for url in files where url.pathExtension == "img" {
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-", maxSplits: 1)
            guard parts.count == 2, let id = Int(parts[0]) else { continue }
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            entries[id] = (String(parts[1]), size)
        }
        index[host] = entries
    }

    func contains(host: String, bookID: Int, lastModified: Date?) -> Bool {
        lock.withLock {
            loadIfNeeded(host)
            return index[host]?[bookID]?.version == Self.version(lastModified)
        }
    }

    /// The stored thumbnail for exactly this cover version.
    func data(host: String, bookID: Int, lastModified: Date?) -> Data? {
        let version = Self.version(lastModified)
        let present = lock.withLock {
            loadIfNeeded(host)
            return index[host]?[bookID]?.version == version
        }
        guard present else { return nil }
        return try? Data(contentsOf: file(host, bookID, version))
    }

    /// Any stored thumbnail of the book, whatever its version (offline fallback).
    func anyData(host: String, bookID: Int) -> Data? {
        let version: String? = lock.withLock {
            loadIfNeeded(host)
            return index[host]?[bookID]?.version
        }
        guard let version else { return nil }
        return try? Data(contentsOf: file(host, bookID, version))
    }

    /// Stores a thumbnail, replacing older versions of the same book.
    func save(_ data: Data, host: String, bookID: Int, lastModified: Date?) throws {
        let version = Self.version(lastModified)
        let directory = directory(host)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var rootURL = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? rootURL.setResourceValues(values)
        try data.write(to: file(host, bookID, version), options: .atomic)
        let old: String? = lock.withLock {
            loadIfNeeded(host)
            let previous = index[host]?[bookID]?.version
            index[host, default: [:]][bookID] = (version, Int64(data.count))
            return previous
        }
        if let old, old != version {
            try? FileManager.default.removeItem(at: file(host, bookID, old))
        }
    }

    /// Removes thumbnails of books that are no longer in the library (or lost their cover).
    func prune(host: String, keeping bookIDs: Set<Int>) {
        let stale: [(Int, String)] = lock.withLock {
            loadIfNeeded(host)
            let entries = index[host] ?? [:]
            let stale = entries.filter { !bookIDs.contains($0.key) }.map { ($0.key, $0.value.version) }
            for (id, _) in stale { index[host]?[id] = nil }
            return stale
        }
        for (id, version) in stale {
            try? FileManager.default.removeItem(at: file(host, id, version))
        }
    }

    /// Number of thumbnails and their total size for a host.
    func usage(host: String) -> (count: Int, bytes: Int64) {
        lock.withLock {
            loadIfNeeded(host)
            let entries = index[host] ?? [:]
            return (entries.count, entries.values.reduce(0) { $0 + $1.size })
        }
    }

    /// Deletes everything.
    func removeAll() {
        lock.withLock {
            index = [:]
            loadedHosts = []
        }
        try? FileManager.default.removeItem(at: root)
    }
}

/// Pre-caches list-size thumbnails for every book with a cover: cancellable (stops starting new
/// downloads), resumable (books already stored are skipped, so the store itself is the progress
/// record), bounded concurrency, and it waits whenever `mayUseNetwork` says no (cellular with
/// "Wi-Fi only", server unavailable).
struct CoverPrefetchJob: Sendable {
    struct Progress: Equatable, Sendable {
        var total: Int
        var done: Int
        var failed: Int
        var bytes: Int64
        /// Waiting for Wi-Fi or for the server.
        var isWaiting = false
    }

    typealias Fetch = @Sendable (_ bookID: Int) async throws -> Data

    let host: String
    let books: [CoverReference]
    let store: OfflineCoverStore
    let fetch: Fetch
    var concurrency = 4
    /// Asked before each download; when it says no, the job waits (polling) until it says yes.
    var mayUseNetwork: @Sendable () async -> Bool = { true }
    var waitInterval: Duration = .seconds(2)

    /// Books still to download.
    var missing: [CoverReference] {
        books.filter { $0.hasCover && !store.contains(host: host, bookID: $0.id, lastModified: $0.lastModified) }
    }

    /// Rough size of the download: the average stored thumbnail when there are enough samples,
    /// otherwise a typical 162×255 WebP.
    static func estimatedBytes(missing: Int, usage: (count: Int, bytes: Int64)) -> Int64 {
        let typical: Int64 = 12 * 1024
        let average = usage.count >= 10 ? max(1024, usage.bytes / Int64(usage.count)) : typical
        return Int64(missing) * average
    }

    /// Runs until every missing thumbnail was tried or the task is cancelled.
    func run(progress: @escaping @Sendable (Progress) -> Void) async -> Progress {
        let todo = missing
        let alreadyStored = books.filter(\.hasCover).count - todo.count
        var state = Progress(total: books.filter(\.hasCover).count, done: alreadyStored, failed: 0, bytes: 0)
        progress(state)
        var next = 0
        await withTaskGroup(of: Result<Int, Error>?.self) { group in
            var running = 0
            while true {
                while running < max(1, concurrency), next < todo.count, !Task.isCancelled {
                    // Wait for permission before each download (Wi-Fi only, server unavailable).
                    while !(await mayUseNetwork()) {
                        if Task.isCancelled { break }
                        if !state.isWaiting {
                            state.isWaiting = true
                            progress(state)
                        }
                        try? await Task.sleep(for: waitInterval)
                    }
                    if Task.isCancelled { break }
                    if state.isWaiting {
                        state.isWaiting = false
                        progress(state)
                    }
                    let book = todo[next]
                    next += 1
                    running += 1
                    group.addTask {
                        do {
                            let data = try await fetch(book.id)
                            try store.save(data, host: host, bookID: book.id, lastModified: book.lastModified)
                            return .success(data.count)
                        } catch is CancellationError {
                            return nil
                        } catch {
                            return .failure(error)
                        }
                    }
                }
                guard running > 0, let result = await group.next() else { break }
                running -= 1
                switch result {
                case .success(let count)?:
                    state.done += 1
                    state.bytes += Int64(count)
                case .failure?:
                    state.failed += 1
                case nil:
                    break
                }
                progress(state)
            }
        }
        return state
    }
}
