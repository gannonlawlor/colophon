import CWAClient
import Foundation
import Testing
@testable import LibrarySync

@Suite("send to")
struct SendToTests {
    @Test func sharingPrefersEPUBThenPDF() {
        #expect(SendFormatPolicy.bestForSharing(["TXT", "PDF", "EPUB"]) == "EPUB")
        #expect(SendFormatPolicy.bestForSharing(["txt", "pdf"]) == "pdf")
        #expect(SendFormatPolicy.bestForSharing(["TXT", "MOBI"]) == "MOBI")
        #expect(SendFormatPolicy.bestForSharing(["XYZ", "TXT"]) == "TXT")
        #expect(SendFormatPolicy.bestForSharing([]) == nil)
    }

    @Test func eReaderChoiceIsAutomaticWithEPUB() {
        let epub = EReaderSendOption(format: "epub", convert: 0, label: "Send Epub")
        let pdf = EReaderSendOption(format: "pdf", convert: 0, label: "Send Pdf")
        let converted = EReaderSendOption(format: "epub", convert: 1, label: "Convert mobi to epub")
        #expect(SendFormatPolicy.bestForEReader([pdf, epub]) == epub)
        #expect(SendFormatPolicy.bestForEReader([converted, pdf]) == pdf, "a file as it is before a conversion")
        #expect(!SendFormatPolicy.eReaderNeedsChoice([pdf, epub]))
        #expect(!SendFormatPolicy.eReaderNeedsChoice([pdf]))
        #expect(SendFormatPolicy.eReaderNeedsChoice([converted, pdf]))
    }

    @Test func refusalsAreRecognised() {
        #expect(SendRefusal.isSMTPNotConfigured("Please configure the SMTP mail settings first..."))
        #expect(SendRefusal.isMissingAddress("Oops! Please update your profile with a valid eReader Email."))
        #expect(!SendRefusal.isSMTPNotConfigured("Oops! Please update your profile with a valid eReader Email."))
    }

    @Test func historyKeepsTheNewestAndReplacesById() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sends-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = SendHistoryStore(fileURL: url, limit: 3)
        var records = (0..<4).map { index in
            SendRecord(date: Date(timeIntervalSince1970: Double(index)), bookID: index, title: "Book \(index)",
                       destination: .ereader, format: "EPUB", state: .queued)
        }
        store.upsert(records)
        #expect(store.load().map(\.bookID) == [3, 2, 1])
        records[3].state = .sent
        store.upsert([records[3]])
        let reloaded = SendHistoryStore(fileURL: url, limit: 3).load()
        #expect(reloaded.count == 3)
        #expect(reloaded.first?.state == .sent)
        store.clear()
        #expect(store.load().isEmpty)
    }

    @Test func followsTheEmailTaskOfEachSend() {
        func task(_ id: String, book: Int, _ state: ServerTask.State, user: String = "editor", error: String? = nil) -> ServerTask {
            ServerTask(id: id, user: user, message: "E-mail: Book send to eReader", bookID: book, state: state, error: error, startTime: nil)
        }
        let first = SendRecord(date: Date(timeIntervalSince1970: 1), bookID: 2, title: "A", destination: .ereader, format: "EPUB", state: .queued)
        let second = SendRecord(date: Date(timeIntervalSince1970: 2), bookID: 2, title: "A", destination: .ereader, format: "EPUB", state: .queued)
        let tasks = [
            task("old", book: 2, .failed, error: "old failure"),
            task("other-user", book: 2, .finished, user: "admin"),
            task("t1", book: 2, .failed, error: "Socket Error sending e-mail: Connection refused"),
            task("t2", book: 2, .running),
        ]
        let changed = EmailTaskFollower.update([second, first], tasks: tasks, user: "Editor", knownBefore: ["old"])
        #expect(changed.count == 2)
        let one = changed.first { $0.id == first.id }
        #expect(one?.taskID == "t1")
        #expect(one?.state == .failed("Socket Error sending e-mail: Connection refused"))
        let two = changed.first { $0.id == second.id }
        #expect(two?.taskID == "t2")
        #expect(two?.state == .queued, "still running")
        // Later the running task finishes.
        let later = EmailTaskFollower.update([two!], tasks: [task("t2", book: 2, .finished)], user: "editor")
        #expect(later.first?.state == .sent)
        #expect(EmailTaskFollower.update([two!], tasks: [], user: "editor").isEmpty)
    }

    @Test func sendToEReaderIsOneAtATime() {
        #expect(BulkAction.sendToEReader.concurrency == 1)
        #expect(!BulkAction.sendToEReader.isMetadata)
        #expect(BulkAction.sendToEReader.title == "Send to e-reader")
    }
}
