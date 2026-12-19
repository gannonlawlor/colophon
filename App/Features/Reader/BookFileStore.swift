import Foundation
import LibraryStore

/// Where downloaded book files live: `Application Support/Colophon/Books/<book id>/<file>`, in
/// the app's own container (not the App Group: only the app reads them), excluded from backups
/// because they can be downloaded again.
struct BookFileStore: Sendable {
    let root: URL

    static func defaultRoot() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Colophon/Books", isDirectory: true)
    }

    func directory(for bookID: Int) -> URL {
        root.appendingPathComponent(String(bookID), isDirectory: true)
    }

    func fileURL(for record: DownloadedBookRecord) -> URL {
        directory(for: record.bookID).appendingPathComponent(record.fileName)
    }

    /// Whether the record's file is on disk.
    func exists(_ record: DownloadedBookRecord) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: record).path)
    }

    /// The local file name for a format. KEPUB is an EPUB with Kobo's sentence spans (`.epub`
    /// lets Readium open it as one); CBR is normalized to a stored `.cbz` on adoption so Readium
    /// opens both CBZ and CBR with instant random-access page turns.
    static func fileName(format: String) -> String {
        switch format.uppercased() {
        case "PDF": "book.pdf"
        case "CBZ", "CBR": "book.cbz"
        default: "book.epub"
        }
    }

    /// Moves a downloaded temporary file into the book's folder (normalizing RAR `.cbr` archives
    /// into a stored `.cbz`), replacing an older copy, and returns its stored file name and size.
    func adopt(_ temporary: URL, bookID: Int, format: String) throws -> (fileName: String, size: Int64) {
        let manager = FileManager.default
        try ensureRoot()
        let directory = directory(for: bookID)
        try? manager.removeItem(at: directory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = Self.fileName(format: format)
        let destination = directory.appendingPathComponent(name)
        let size: Int64
        do {
            if ComicArchive.isComicFormat(format) {
                size = try ComicArchive.prepareForReading(source: temporary, format: format, destination: destination)
            } else {
                try manager.moveItem(at: temporary, to: destination)
                size = (try? manager.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            }
        } catch {
            try? manager.removeItem(at: directory)
            try? manager.removeItem(at: temporary)
            throw error
        }
        // The client downloads into a folder of its own; remove it once it is empty.
        let folder = temporary.deletingLastPathComponent()
        if (try? manager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? manager.removeItem(at: folder)
        }
        return (name, size)
    }

    func remove(bookID: Int) {
        try? FileManager.default.removeItem(at: directory(for: bookID))
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Deletes folders no record points to (a book deleted on the server, an interrupted
    /// download) and returns the book ids whose record has no file any more.
    func sweep(keeping records: [DownloadedBookRecord]) -> [Int] {
        let manager = FileManager.default
        let kept = Set(records.map(\.bookID))
        if let folders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for folder in folders where Int(folder.lastPathComponent).map({ !kept.contains($0) }) ?? true {
                try? manager.removeItem(at: folder)
            }
        }
        return records.filter { !exists($0) }.map(\.bookID)
    }

    /// Total bytes of the downloaded files.
    func totalSize(_ records: [DownloadedBookRecord]) -> Int64 {
        records.reduce(0) { $0 + $1.fileSize }
    }

    private func ensureRoot() throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: root.path) else { return }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
