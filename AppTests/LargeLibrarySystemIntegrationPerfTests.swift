import CoreSpotlight
import Foundation
import LibraryStore
import Testing
@testable import Colophon

/// Spotlight and widget snapshot cost on a large library (release plan 1.4, docs/PERFORMANCE.md).
/// Opt-in: runs only when `COLOPHON_PERF_BOOKS` is set (pass `TEST_RUNNER_COLOPHON_PERF_BOOKS=20000`
/// to xcodebuild). Uses the real Spotlight index of the test host and deletes its items afterwards.
@Suite("large library: Spotlight and widget cost", .serialized,
       .enabled(if: LargeLibraryPerf.books > 0, "set TEST_RUNNER_COLOPHON_PERF_BOOKS"))
@MainActor
struct LargeLibrarySystemIntegrationPerfTests {
    @Test func spotlightAndWidgetCost() async throws {
        let count = LargeLibraryPerf.books
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LibraryStore(url: folder.appendingPathComponent("library.sqlite"))
        try store.upsertBooks(SyntheticLibrary.books(count: count))
        var report: [String: Double] = [:]

        report["entriesSeconds"] = try LargeLibraryPerf.seconds { _ = try SpotlightIndexer.entries(store) }
        let entries = try SpotlightIndexer.entries(store)
        report["fingerprintSeconds"] = LargeLibraryPerf.seconds { _ = SpotlightIndexer.fingerprint(entries) }
        report["itemsSeconds"] = LargeLibraryPerf.seconds { _ = entries.map(SpotlightIndexer.item) }

        var indexer = SpotlightIndexer()
        indexer.digestsURL = folder.appendingPathComponent("digests.json")
        let defaults = freshDefaults()
        await indexer.removeAll(defaults: defaults)
        var start = Date()
        let first = await indexer.update(store: store, defaults: defaults)
        report["firstIndexSeconds"] = Date().timeIntervalSince(start)
        report["firstIndexBooks"] = Double(first?.indexed ?? -1)

        start = Date()
        _ = await indexer.update(store: store, defaults: defaults)
        report["unchangedSeconds"] = Date().timeIntervalSince(start)

        // One changed book: incremental, and what the old whole rebuild cost.
        let ids = try store.bookIDs(matching: BookQuery())
        var changed = try #require(SyntheticLibrary.books(count: count).first { $0.id == ids[5] })
        changed.title += " (Revised)"
        try store.upsertBooks([changed])
        start = Date()
        let incremental = await indexer.update(store: store, defaults: defaults)
        report["oneChangeIncrementalSeconds"] = Date().timeIntervalSince(start)
        report["oneChangeIncrementalBooks"] = Double(incremental?.indexed ?? -1)
        changed.title += "!"
        try store.upsertBooks([changed])
        var rebuilding = SpotlightIndexer()
        rebuilding.digestsURL = nil
        start = Date()
        let rebuild = await rebuilding.update(store: store, defaults: defaults)
        report["oneChangeRebuildSeconds"] = Date().timeIntervalSince(start)
        report["oneChangeRebuildBooks"] = Double(rebuild?.indexed ?? -1)
        await indexer.removeAll(defaults: defaults)

        // Widget snapshot (six newest books; covers stubbed).
        let writer = WidgetSnapshotWriter(folder: folder.appendingPathComponent("widget"), coverData: { _ in nil }, reload: {})
        start = Date()
        await writer.update(store: store)
        report["widgetSnapshotSeconds"] = Date().timeIntervalSince(start)

        let json = try JSONSerialization.data(withJSONObject: report.mapValues { ($0 * 1000).rounded() / 1000 }, options: .sortedKeys)
        print("PERF spotlight+widget books=\(count) " + String(decoding: json, as: UTF8.self))
        #expect(incremental?.indexed == 1)
    }
}

enum LargeLibraryPerf {
    static let books = Int(ProcessInfo.processInfo.environment["COLOPHON_PERF_BOOKS"] ?? "") ?? 0

    static func seconds(_ body: () throws -> Void) rethrows -> Double {
        let start = Date()
        try body()
        return Date().timeIntervalSince(start)
    }
}
