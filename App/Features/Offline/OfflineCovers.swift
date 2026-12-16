import CWAClient
import Foundation
import LibraryStore
import Nuke
import Observation
import os
import UIKit

/// "Keep Covers Offline": the setting, the pre-cache job (estimate first, progress, cancel,
/// resume on the next foreground or after a sync), storage usage and clearing caches.
@MainActor
@Observable
final class OfflineCovers {
    enum Keys {
        static let keepCovers = "offline.keepCovers"
        static let allowCellular = "offline.allowCellular"
    }

    let store: OfflineCoverStore
    private let defaults: UserDefaults
    private let pipeline: ImagePipeline

    /// The setting (per device). Turning it on goes through `start()` after the estimate.
    private(set) var keepCovers: Bool
    /// Download over cellular too (off by default: Wi-Fi only).
    var allowCellular: Bool {
        didSet { defaults.set(allowCellular, forKey: Keys.allowCellular) }
    }
    private(set) var progress: CoverPrefetchJob.Progress?
    private(set) var isRunning = false
    private(set) var usage: (count: Int, bytes: Int64) = (0, 0)
    private(set) var browsingCacheBytes: Int64 = 0

    private var client: CWAClient?
    private var library: LibraryStore?
    private var mayUseNetwork: @MainActor () -> Bool = { true }
    private var task: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.jackabee.colophon", category: "OfflineCovers")

    init(store: OfflineCoverStore, defaults: UserDefaults, pipeline: ImagePipeline) {
        self.store = store
        self.defaults = defaults
        self.pipeline = pipeline
        keepCovers = defaults.bool(forKey: Keys.keepCovers)
        allowCellular = defaults.bool(forKey: Keys.allowCellular)
    }

    var host: String { cacheHost ?? client?.configuration.baseURL.host() ?? "" }
    private var cacheHost: String?

    /// - Parameters:
    ///   - cacheHost: the profile's fixed cache host (thumbnails stay valid when the address changes).
    ///   - mayUseNetwork: the server is available and the network is allowed (Wi-Fi only).
    func reset(client: CWAClient?, library: LibraryStore?, cacheHost: String? = nil,
               mayUseNetwork: @escaping @MainActor () -> Bool) {
        cancel()
        self.client = client
        self.cacheHost = cacheHost
        self.library = library
        self.mayUseNetwork = mayUseNetwork
        progress = nil
        refreshUsage()
    }

    private func references() -> [CoverReference] {
        ((try? library?.coverReferences()) ?? []).filter(\.hasCover)
    }

    /// Covers still to download and the estimated size, for the confirmation before starting.
    func estimate() -> (missing: Int, bytes: Int64) {
        let missing = references().filter { !store.contains(host: host, bookID: $0.id, lastModified: $0.lastModified) }.count
        return (missing, CoverPrefetchJob.estimatedBytes(missing: missing, usage: store.usage(host: host)))
    }

    /// Switches the setting on and starts (or resumes) the download.
    func start() {
        keepCovers = true
        defaults.set(true, forKey: Keys.keepCovers)
        run()
    }

    /// Switches the setting off and stops the download; what was stored stays until cleared.
    func turnOff() {
        keepCovers = false
        defaults.set(false, forKey: Keys.keepCovers)
        cancel()
    }

    /// Next foreground, after a sync, or when the server is back: download what is missing.
    func resumeIfNeeded() {
        guard keepCovers, !isRunning, client != nil else { return }
        let missing = estimate().missing
        if missing > 0 { run() } else { refreshUsage() }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    private func run() {
        guard let client, !isRunning else { return }
        let refs = references()
        let host = self.host
        store.prune(host: host, keeping: Set(refs.map(\.id)))
        let gate = self.mayUseNetwork
        let job = CoverPrefetchJob(
            host: host, books: refs, store: store,
            fetch: { id in try await client.coverData(bookID: id, resolution: .small) },
            mayUseNetwork: { await gate() }
        )
        isRunning = true
        task = Task { [weak self] in
            let background = UIApplication.shared.beginBackgroundTask(withName: "Offline covers") {}
            let result = await job.run { progress in
                Task { @MainActor in self?.progress = progress }
            }
            UIApplication.shared.endBackgroundTask(background)
            guard let self else { return }
            self.progress = result
            self.isRunning = false
            self.task = nil
            self.refreshUsage()
            self.logger.info("Offline covers: \(result.done)/\(result.total), \(result.failed) failed")
        }
    }

    func refreshUsage() {
        let nextUsage = store.usage(host: host)
        let nextCacheBytes = Int64((pipeline.configuration.dataCache as? DataCache)?.totalSize ?? 0)
        if usage.count != nextUsage.count || usage.bytes != nextUsage.bytes {
            usage = nextUsage
        }
        if browsingCacheBytes != nextCacheBytes {
            browsingCacheBytes = nextCacheBytes
        }
    }

    /// Computes cover cache disk usage off the main thread and only notifies observers when values change.
    func refreshUsageInBackground() async {
        let store = self.store
        let host = self.host
        let dataCache = pipeline.configuration.dataCache as? DataCache
        let (nextUsage, nextCacheBytes) = await Task.detached(priority: .utility) {
            let usage = store.usage(host: host)
            let bytes = Int64(dataCache?.totalSize ?? 0)
            return (usage, bytes)
        }.value
        guard !Task.isCancelled else { return }
        if usage.count != nextUsage.count || usage.bytes != nextUsage.bytes {
            usage = nextUsage
        }
        if browsingCacheBytes != nextCacheBytes {
            browsingCacheBytes = nextCacheBytes
        }
    }

    /// Deletes the browsing cover cache and the offline thumbnails, and turns the setting off.
    func clearCaches() {
        turnOff()
        pipeline.cache.removeAll()
        store.removeAll()
        progress = nil
        refreshUsage()
    }

    static func format(bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
