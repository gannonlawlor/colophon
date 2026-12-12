import CoreSpotlight
import Foundation
import LibraryStore
import Testing
import UIKit
@testable import Colophon

@Suite("system integration")
@MainActor
struct SystemIntegrationTests {
    func store() throws -> LibraryStore {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks((1...8).map { id in
            BookInput(id: id, uuid: "u\(id)", title: "Book \(id)", titleSort: "Book \(id)", authors: ["Author \(id)"],
                      authorSort: "Author \(id)", series: id == 2 ? "Saga" : nil, seriesIndex: id == 2 ? 3 : nil,
                      tags: id == 2 ? ["Fantasy", "Dragons"] : [], hasCover: id != 3,
                      dateAdded: Date(timeIntervalSince1970: TimeInterval(1_790_000_000 + id * 100)), isArchived: id == 8)
        })
        return store
    }

    // MARK: Deep links

    @Test(arguments: [
        ("colophon://book/42", DeepLink.book(42)),
        ("COLOPHON://Book/7", .book(7)),
        ("colophon://shelf/3", .shelf(serverID: 3, magic: false)),
        ("colophon://shelf/magic/5", .shelf(serverID: 5, magic: true)),
        ("colophon://needs-attention", .place(.attention)),
        ("colophon://wishlist", .place(.wishlist)),
        ("colophon://recently-added", .place(.recentlyAdded)),
        ("colophon://library", .place(.library)),
        ("colophon://home", .place(.home)),
        ("colophon://search", .place(.search)),
    ])
    func linksParseAndRoundTrip(text: String, expected: DeepLink) throws {
        let link = try #require(DeepLink(URL(string: text)!))
        #expect(link == expected)
        #expect(DeepLink(link.url) == link)
    }

    @Test(arguments: ["https://book/1", "colophon://book/abc", "colophon://book/0", "colophon://book", "colophon://book/1/2",
                      "colophon://delete/1", "colophon://shelf/magic"])
    func badLinksAreIgnored(text: String) {
        #expect(DeepLink(URL(string: text)!) == nil)
    }

    @Test func linksNavigate() throws {
        let store = try store()
        try store.replaceShelves([ShelfInput(serverID: 9, kind: .regular, name: "Picks", isPublic: false, icon: nil, bookIDs: [1])])
        let navigator = AppNavigator()
        DeepLink.book(5).open(in: navigator, store: store)
        #expect(navigator.pendingBook == 5)
        DeepLink.shelf(serverID: 9, magic: false).open(in: navigator, store: store)
        guard case .shelf = navigator.destination else { Issue.record("not a shelf: \(navigator.destination)"); return }
        DeepLink.shelf(serverID: 99, magic: false).open(in: navigator, store: store)
        #expect(navigator.destination == .shelves, "unknown shelf: the list")
        DeepLink.place(.attention).open(in: navigator, store: store)
        #expect(navigator.destination == .attention && navigator.tab == .settings)
    }

    // MARK: Spotlight

    final class SpotlightLog: @unchecked Sendable {
        let lock = NSLock()
        var indexed: [[String]] = []
        var deleted: [[String]] = []
        var deletes = 0
    }

    func spotlightIndexer(_ log: SpotlightLog, digests: URL?) -> SpotlightIndexer {
        var indexer = SpotlightIndexer()
        indexer.isAvailable = { true }
        indexer.index = { items in log.lock.withLock { log.indexed.append(items.map(\.uniqueIdentifier)) } }
        indexer.delete = { ids in log.lock.withLock { log.deleted.append(ids) } }
        indexer.deleteAll = { log.lock.withLock { log.deletes += 1 } }
        indexer.digestsURL = digests
        return indexer
    }

    func temporaryDigestsURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("spotlight-\(UUID().uuidString).json")
    }

    @Test func spotlightIndexesUnarchivedBooksOnceUntilTheyChange() async throws {
        let store = try store()
        let defaults = freshDefaults()
        let log = SpotlightLog()
        let indexer = spotlightIndexer(log, digests: temporaryDigestsURL())

        await indexer.update(store: store, defaults: defaults)
        #expect(log.indexed.flatMap { $0 }.sorted() == (1...7).map { "book-\($0)" }.sorted(), "archived book 8 left out")
        await indexer.update(store: store, defaults: defaults)
        #expect(log.indexed.count == 1, "unchanged: not re-indexed")

        try store.upsertBooks([BookInput(id: 9, uuid: "u9", title: "New", titleSort: "New", authors: ["A"], authorSort: "A",
                                         dateAdded: Date(timeIntervalSince1970: 1_800_000_000))])
        await indexer.update(store: store, defaults: defaults)
        #expect(log.indexed.count == 2 && log.indexed.last == ["book-9"], "only the new book is sent")
        #expect(log.deletes == 1, "no rebuild")

        await indexer.removeAll(defaults: defaults)
        #expect(log.deletes == 2)
        await indexer.update(store: store, defaults: defaults)
        #expect(log.indexed.count == 3 && log.indexed.last?.count == 8, "after sign-out the next sign-in indexes everything again")
    }

    /// A large library changes a little between syncs: only what changed is sent (docs/PERFORMANCE.md).
    @Test func spotlightSendsOnlyChangedAndRemovedBooks() async throws {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks(SyntheticLibrary.books(count: 1_200))
        let defaults = freshDefaults()
        let log = SpotlightLog()
        let indexer = spotlightIndexer(log, digests: temporaryDigestsURL())
        let first = try #require(await indexer.update(store: store, defaults: defaults))
        #expect(first.rebuilt && log.deletes == 1)
        let visible = first.indexed
        #expect(log.indexed.allSatisfy { $0.count <= SpotlightIndexer.batchSize })

        // One book renamed, one deleted, one added.
        let ids = try store.bookIDs(matching: BookQuery())
        var renamed = try #require(SyntheticLibrary.books(count: 1_200).first { $0.id == ids[10] })
        renamed.title += " (Revised)"
        try store.upsertBooks([renamed])
        try store.deleteBooks(ids: [ids[20]])
        try store.upsertBooks([BookInput(id: 7, uuid: "new", title: "Brand New", titleSort: "Brand New", authors: ["A"],
                                         authorSort: "A", dateAdded: Date(timeIntervalSince1970: 1_900_000_000))])
        log.indexed = []
        let second = try #require(await indexer.update(store: store, defaults: defaults))
        #expect(!second.rebuilt && log.deletes == 1)
        #expect(Set(log.indexed.flatMap { $0 }) == ["book-\(ids[10])", "book-7"])
        #expect(log.deleted.flatMap { $0 } == ["book-\(ids[20])"])
        #expect(second.indexed == 2 && second.deleted == 1 && visible > 1_000)

        // Without digests (no file location) every change rebuilds, as before.
        let plain = spotlightIndexer(SpotlightLog(), digests: nil)
        let rebuilt = try #require(await plain.update(store: store, defaults: freshDefaults()))
        #expect(rebuilt.rebuilt)
    }

    @Test func spotlightItemCarriesSeriesTagsAndLink() throws {
        let entries = try SpotlightIndexer.entries(store())
        let entry = try #require(entries.first { $0.id == 2 })
        let item = SpotlightIndexer.item(entry)
        #expect(item.uniqueIdentifier == "book-2")
        #expect(item.attributeSet.title == "Book 2")
        #expect(item.attributeSet.contentDescription == "Author 2 · Saga #3")
        #expect(item.attributeSet.keywords == ["Fantasy", "Dragons", "Saga"])
        #expect(item.attributeSet.contentURL == URL(string: "colophon://book/2"))
        #expect(SpotlightIndexer.bookID(from: "book-2") == 2)
        #expect(SpotlightIndexer.bookID(from: "shelf-2") == nil)
    }

    @Test func fingerprintIsStableAndSensitive() throws {
        let entries = try SpotlightIndexer.entries(store())
        #expect(SpotlightIndexer.fingerprint(entries) == SpotlightIndexer.fingerprint(entries.reversed()))
        var changed = entries
        changed[0].title += "!"
        #expect(SpotlightIndexer.fingerprint(changed) != SpotlightIndexer.fingerprint(entries))
    }

    // MARK: Widget snapshot

    @Test func widgetSnapshotHasTheNewestBooksAndCachedCovers() async throws {
        let store = try store()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widget-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var fetched: [Int] = []
            var reloads = 0
        }
        let counter = Counter()
        let png = try #require(Self.tinyPNG)
        var writer = WidgetSnapshotWriter(folder: folder, coverData: { id in
            counter.lock.withLock { counter.fetched.append(id) }
            return png
        })
        writer.reload = { counter.lock.withLock { counter.reloads += 1 } }

        await writer.update(store: store, now: Date(timeIntervalSince1970: 1_800_000_000))
        let snapshot = try #require(RecentlyAddedSnapshot.load(from: folder))
        #expect(snapshot.books.map(\.id) == [7, 6, 5, 4, 3, 2], "newest first, archived 8 left out, six books")
        #expect(snapshot.libraryCount == 8)
        #expect(snapshot.isSignedIn)
        #expect(snapshot.books.first { $0.id == 3 }?.coverFile == nil, "no cover: generated in the widget")
        #expect(counter.fetched.sorted() == [2, 4, 5, 6, 7])
        let file = try #require(snapshot.books[0].coverFile)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path))
        #expect(counter.reloads == 1)

        await writer.update(store: store)
        #expect(counter.fetched.count == 5, "covers are cached")
        #expect(counter.reloads == 1, "unchanged snapshot: no reload")

        writer.clear()
        let cleared = try #require(RecentlyAddedSnapshot.load(from: folder))
        #expect(!cleared.isSignedIn && cleared.books.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path), "covers removed")
    }

    @Test func thumbnailsAreJPEG() throws {
        let png = try #require(Self.tinyPNG)
        let jpeg = try #require(WidgetSnapshotWriter.thumbnailJPEG(png, maxPixels: 300))
        #expect(jpeg.prefix(2) == Data([0xFF, 0xD8]))
        #expect(WidgetSnapshotWriter.thumbnailJPEG(Data("not an image".utf8), maxPixels: 300) == nil)
    }

    /// A 2×3 PNG.
    static let tinyPNG: Data? = {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 3))
        return renderer.pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 3))
        }
    }()

    // MARK: Intents

    @Test func intentSearchAndRecentlyAdded() throws {
        let store = try store()
        #expect(try BookSearch.books(matching: "Book 2", store: store, limit: 25).map(\.id).contains(2))
        #expect(try BookSearch.books(matching: "Dragons", store: store, limit: 25).map(\.id) == [2], "tags are searched")
        #expect(try BookSearch.recentlyAdded(store: store, count: 3).map(\.id) == [7, 6, 5])
    }
}
