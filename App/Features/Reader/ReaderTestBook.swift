#if DEBUG
import Foundation

extension AppModel {
    /// Opens the book file a UI test passed in (`AppConfiguration.readerTestBook`), in the
    /// synthetic library only. Debug builds only.
    func openReaderTestBookIfAsked() {
        guard let (data, format) = AppConfiguration.readerTestBook, reading.presented == nil else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ReaderTestBook", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("book.\(format.lowercased())")
        do { try data.write(to: file) } catch { return }
        reading.presented = ReaderBook(bookID: 1, uuid: "reader-test-book", title: "Reader Test Book", authors: "Colophon",
                                       format: format, fileURL: file)
    }
}
#endif
