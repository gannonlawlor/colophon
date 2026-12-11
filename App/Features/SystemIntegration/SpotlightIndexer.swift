import CoreSpotlight
import CWAClient
import Foundation
import LibraryStore
import os
import UniformTypeIdentifiers

/// Puts the library's books in Spotlight (title, authors, series, tags), so a search on the
/// device finds them; opening a result opens the book. Archived books are left out. Nothing is
/// sent when the library is unchanged (a fingerprint of ids and modification times). Otherwise
/// only the books that changed are indexed again and the books that went are deleted, using a
/// digest per book kept in a file (`digestsURL`); without that file (the first run, or after
/// sign-out) the index is rebuilt. Runs in batches, off the main actor; sign-out deletes it.
///
/// Incremental since the large-library measurements (docs/PERFORMANCE.md): a whole rebuild after
/// every change sent every book of a 20,000-book library to Spotlight again after each sync that
/// touched one book.
struct SpotlightIndexer: Sendable {
    static let domain = "com.jackabee.colophon.books"
    private static let fingerprintKey = "spotlight.fingerprint"
    private static let logger = Logger(subsystem: "com.jackabee.colophon", category: "Spotlight")
    static let batchSize = 500

    /// What one book contributes.
    struct Entry: Sendable, Equatable {
        var id: Int
        var title: String
        var authors: String
        var series: String?
        var seriesIndex: Double?
        var tags: [String]
        var dateAdded: Date
        var lastModified: Date?
    }

    var index: @Sendable ([CSSearchableItem]) async throws -> Void = { items in
        try await CSSearchableIndex.default().indexSearchableItems(items)
    }
    var delete: @Sendable ([String]) async throws -> Void = { identifiers in
        try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers)
    }
    var deleteAll: @Sendable () async throws -> Void = {
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [SpotlightIndexer.domain])
    }
    var isAvailable: @Sendable () -> Bool = { CSSearchableIndex.isIndexingAvailable() }
    /// Where the per-book digests of the indexed set are kept; `nil` rebuilds on every change.
    var digestsURL: URL? = SpotlightIndexer.defaultDigestsURL

    static let live = SpotlightIndexer()

    static var defaultDigestsURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Colophon/spotlight-digests.json")
    }

    /// What `update` sent, for tests and the log.
    struct UpdateResult: Equatable {
        var rebuilt = false
        var indexed = 0
        var deleted = 0
    }

    /// Brings the index in step with the books: nothing when unchanged, the changed books
    /// otherwise, everything when no digests are known.
    @discardableResult
    func update(store: LibraryStore, defaults: UserDefaults) async -> UpdateResult? {
        guard isAvailable() else { return nil }
        do {
            let entries = try Self.entries(store)
            let fingerprint = Self.fingerprint(entries)
            guard defaults.string(forKey: Self.fingerprintKey) != fingerprint else { return UpdateResult() }
            let digests = Dictionary(entries.map { ($0.id, Self.digest($0)) }, uniquingKeysWith: { first, _ in first })
            var result = UpdateResult()
            let previous = loadDigests()
            if let previous {
                let changed = entries.filter { previous[$0.id] != digests[$0.id] }
                let gone = previous.keys.filter { digests[$0] == nil }.map(Self.identifier(for:))
                for start in stride(from: 0, to: gone.count, by: Self.batchSize) {
                    try await delete(Array(gone[start..<min(start + Self.batchSize, gone.count)]))
                }
                for start in stride(from: 0, to: changed.count, by: Self.batchSize) {
                    try await index(changed[start..<min(start + Self.batchSize, changed.count)].map(Self.item))
                }
                result.indexed = changed.count
                result.deleted = gone.count
            } else {
                try await deleteAll()
                for start in stride(from: 0, to: entries.count, by: Self.batchSize) {
                    try await index(entries[start..<min(start + Self.batchSize, entries.count)].map(Self.item))
                }
                result.rebuilt = true
                result.indexed = entries.count
            }
            saveDigests(digests)
            defaults.set(fingerprint, forKey: Self.fingerprintKey)
            Self.logger.notice("Spotlight: \(result.rebuilt ? "rebuilt" : "updated", privacy: .public) with \(result.indexed) books, \(result.deleted) removed")
            return result
        } catch {
            // The digests no longer describe the index: the next update rebuilds it.
            removeDigests()
            Self.logger.error("Spotlight update failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
            return nil
        }
    }

    func removeAll(defaults: UserDefaults) async {
        defaults.removeObject(forKey: Self.fingerprintKey)
        removeDigests()
        guard isAvailable() else { return }
        do { try await deleteAll() } catch {
            Self.logger.error("Spotlight delete failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
    }

    /// One book's digest: everything `item` shows (a change means the item must be sent again).
    static func digest(_ entry: Entry) -> UInt64 {
        var hasher = Hasher.stable()
        hasher.combine("\(entry.title)|\(entry.authors)|\(entry.series ?? "")|\(entry.seriesIndex ?? -1)|\(entry.tags.joined(separator: ","))|\(entry.dateAdded.timeIntervalSince1970)|\(entry.lastModified?.timeIntervalSince1970 ?? 0)")
        return hasher.value
    }

    private func loadDigests() -> [Int: UInt64]? {
        guard let digestsURL, let data = try? Data(contentsOf: digestsURL),
              let stored = try? JSONDecoder().decode([String: UInt64].self, from: data) else { return nil }
        return Dictionary(stored.compactMap { key, value in Int(key).map { ($0, value) } }, uniquingKeysWith: { first, _ in first })
    }

    private func saveDigests(_ digests: [Int: UInt64]) {
        guard let digestsURL else { return }
        let stored = Dictionary(digests.map { (String($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        do {
            try FileManager.default.createDirectory(at: digestsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stored).write(to: digestsURL, options: .atomic)
        } catch {
            removeDigests()
        }
    }

    private func removeDigests() {
        guard let digestsURL else { return }
        try? FileManager.default.removeItem(at: digestsURL)
    }

    static func entries(_ store: LibraryStore) throws -> [Entry] {
        var query = BookQuery()
        query.filter.archived = .hide
        let ids = try store.bookIDs(matching: query)
        var entries: [Entry] = []
        entries.reserveCapacity(ids.count)
        for start in stride(from: 0, to: ids.count, by: 400) {
            let page = Array(ids[start..<min(start + 400, ids.count)])
            let tags = try store.tagNames(bookIDs: page)
            for book in try store.books(ids: page) {
                entries.append(Entry(id: book.id, title: book.title, authors: book.authors, series: book.seriesName,
                                     seriesIndex: book.seriesIndex, tags: tags[book.id] ?? [], dateAdded: book.dateAdded,
                                     lastModified: book.lastModified))
            }
        }
        return entries
    }

    static func fingerprint(_ entries: [Entry]) -> String {
        var hasher = Hasher.stable()
        for entry in entries.sorted(by: { $0.id < $1.id }) {
            hasher.combine("\(entry.id)|\(entry.title)|\(entry.authors)|\(entry.series ?? "")|\(entry.tags.joined(separator: ","))|\(entry.lastModified?.timeIntervalSince1970 ?? 0)")
        }
        return "\(entries.count)-\(hasher.value)"
    }

    static func item(_ entry: Entry) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .content)
        attributes.title = entry.title
        attributes.displayName = entry.title
        var description = entry.authors
        if let series = entry.series {
            let number = entry.seriesIndex.map { " #" + $0.formatted(.number.precision(.fractionLength(0...2))) } ?? ""
            description += description.isEmpty ? "\(series)\(number)" : " · \(series)\(number)"
        }
        attributes.contentDescription = description
        attributes.authorNames = entry.authors.components(separatedBy: " & ")
        attributes.keywords = entry.tags + (entry.series.map { [$0] } ?? [])
        attributes.addedDate = entry.dateAdded
        attributes.contentURL = DeepLink.book(entry.id).url
        let item = CSSearchableItem(uniqueIdentifier: identifier(for: entry.id), domainIdentifier: domain, attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }

    static func identifier(for bookID: Int) -> String { "book-\(bookID)" }

    /// The book id in a Spotlight result's identifier.
    static func bookID(from identifier: String) -> Int? {
        guard identifier.hasPrefix("book-") else { return nil }
        return Int(identifier.dropFirst(5))
    }
}

/// FNV-1a: stable across launches (Swift's `Hasher` is seeded per process).
struct StableHasher {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func combine(_ text: String) {
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x100_0000_01b3
        }
        value ^= 0xff
        value = value &* 0x100_0000_01b3
    }
}

extension Hasher {
    static func stable() -> StableHasher { StableHasher() }
}
