#if DEBUG
import Foundation

extension AppModel {
    /// Opens the book file a UI test passed in (`AppConfiguration.readerTestBook`), in the
    /// synthetic library only. Debug builds only.
    func openReaderTestBookIfAsked() {
        guard let (data, format) = AppConfiguration.readerTestBook, reading.presented == nil else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ReaderTestBook", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rawFile = directory.appendingPathComponent("raw.\(format.lowercased())")
        let targetFile = directory.appendingPathComponent(BookFileStore.fileName(format: format))
        try? FileManager.default.removeItem(at: rawFile)
        try? FileManager.default.removeItem(at: targetFile)
        do {
            try data.write(to: rawFile)
            if ComicArchive.isComicFormat(format) {
                _ = try ComicArchive.prepareForReading(source: rawFile, format: format, destination: targetFile)
            } else {
                try FileManager.default.moveItem(at: rawFile, to: targetFile)
            }
        } catch { return }
        reading.presented = ReaderBook(bookID: 1, uuid: "reader-test-book", title: "Reader Test Book", authors: "Colophon",
                                       format: format, fileURL: targetFile)
    }
}
#endif
