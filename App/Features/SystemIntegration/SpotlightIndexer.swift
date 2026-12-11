import CoreSpotlight
import CWAClient
import Foundation
import LibraryStore
import os
import UniformTypeIdentifiers

/// Puts the library's books in Spotlight (title, authors, series, tags), so a search on the
/// device finds them; opening a result opens the book. Archived books are left out. The index
/// is rebuilt only when the library changed (a fingerprint of ids and modification times), in
/// batches, off the main actor; sign-out deletes it.
struct SpotlightIndexer: Sendable {
    static let domain = "com.jackabee.colophon.books"
    private static let fingerprintKey = "spotlight.fingerprint"
    private static let logger = Logger(subsystem: "com.jackabee.colophon", category: "Spotlight")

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
    var deleteAll: @Sendable () async throws -> Void = {
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [SpotlightIndexer.domain])
    }
    var isAvailable: @Sendable () -> Bool = { CSSearchableIndex.isIndexingAvailable() }

    static let live = SpotlightIndexer()

    /// Rebuilds the index when the books differ from the last indexed set.
    func update(store: LibraryStore, defaults: UserDefaults) async {
        guard isAvailable() else { return }
        do {
            let entries = try Self.entries(store)
            let fingerprint = Self.fingerprint(entries)
            guard defaults.string(forKey: Self.fingerprintKey) != fingerprint else { return }
            try await deleteAll()
            for start in stride(from: 0, to: entries.count, by: 500) {
                let batch = entries[start..<min(start + 500, entries.count)]
                try await index(batch.map(Self.item))
            }
            defaults.set(fingerprint, forKey: Self.fingerprintKey)
            Self.logger.notice("Spotlight: indexed \(entries.count) books")
        } catch {
            Self.logger.error("Spotlight update failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
    }

    func removeAll(defaults: UserDefaults) async {
        defaults.removeObject(forKey: Self.fingerprintKey)
        guard isAvailable() else { return }
        do { try await deleteAll() } catch {
            Self.logger.error("Spotlight delete failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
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
