import CWAClient
import Foundation
import ImageIO
import LibraryStore
import os
import UniformTypeIdentifiers
import WidgetKit

/// Writes `RecentlyAddedSnapshot` (the newest books and small JPEG covers) for the widget and
/// asks WidgetKit to reload. Covers are fetched once per book and modification time; files for
/// books that dropped out are deleted. Archived books are left out.
struct WidgetSnapshotWriter: Sendable {
    static let bookCount = 6
    private static let logger = Logger(subsystem: "com.jackabee.colophon", category: "Widget")

    let folder: URL
    /// The small cover from the server (`nil` when the book has none or it failed).
    var coverData: @Sendable (_ bookID: Int) async -> Data?
    var reload: @Sendable () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: RecentlyAddedSnapshot.widgetKind) }

    func update(store: LibraryStore, now: Date = Date()) async {
        do {
            var query = BookQuery()
            query.sort = .dateAdded
            query.ascending = false
            query.filter.archived = .hide
            let books = try store.books(matching: query, limit: Self.bookCount)
            let previous = RecentlyAddedSnapshot.load(from: folder)
            var entries: [RecentlyAddedSnapshot.Book] = []
            for book in books {
                entries.append(RecentlyAddedSnapshot.Book(
                    id: book.id, title: book.title, authors: book.authors, dateAdded: book.dateAdded,
                    coverFile: await coverFile(for: book)
                ))
            }
            let snapshot = RecentlyAddedSnapshot(generatedAt: now, books: entries, libraryCount: try store.totalBookCount(),
                                                 isSignedIn: true)
            if let previous, previous.books == snapshot.books, previous.libraryCount == snapshot.libraryCount, previous.isSignedIn {
                return
            }
            try snapshot.write(to: folder)
            removeCovers(except: Set(entries.compactMap(\.coverFile)))
            reload()
        } catch {
            Self.logger.error("Widget snapshot failed: \(LogSafe.error(error), privacy: .public) (\(error.localizedDescription, privacy: .private))")
        }
    }

    /// Sign-out: the widget shows "Open Colophon to sign in".
    func clear() {
        try? RecentlyAddedSnapshot.signedOut.write(to: folder)
        removeCovers(except: [])
        reload()
    }

    static func coverName(bookID: Int, lastModified: Date?) -> String {
        "cover-\(bookID)-\(Int(lastModified?.timeIntervalSince1970 ?? 0)).jpg"
    }

    private func coverFile(for book: BookListItem) async -> String? {
        guard book.hasCover else { return nil }
        let name = Self.coverName(bookID: book.id, lastModified: book.lastModified)
        let url = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return name }
        guard let data = await coverData(book.id), let jpeg = Self.thumbnailJPEG(data, maxPixels: 300) else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try jpeg.write(to: url, options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    private func removeCovers(except keep: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for file in files where file.hasPrefix("cover-") && !keep.contains(file) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
        }
    }

    /// Any image data (the server sends WebP) as a JPEG whose longer side is at most `maxPixels`.
    static func thumbnailJPEG(_ data: Data, maxPixels: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary)
        else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
