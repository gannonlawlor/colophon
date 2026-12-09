import CWAClient
import Foundation
import Testing
@testable import UploadKit

@Suite("upload kit")
struct UploadKitTests {
    func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("uploadkit-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func inboxStagesUpdatesAndLists() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = UploadInbox(root: root.appendingPathComponent("inbox"))
        let source = root.appendingPathComponent("My Book.epub")
        try Data("book".utf8).write(to: source)

        let first = try inbox.stage(source, target: .newBook, origin: .shareExtension, knownMaxBookID: 35)
        #expect(first.byteCount == 4)
        #expect(first.state == .waiting)
        #expect(try Data(contentsOf: inbox.stagedFile(first)) == Data("book".utf8))
        let second = try inbox.stage(source, fileName: "a/b:c.pdf", target: .addFormat(bookID: 7), origin: .app)
        #expect(second.fileName == "a-b-c.pdf", "no path separators")

        let updated = inbox.update(first.id) { $0.state = .accepted }
        #expect(updated?.state == .accepted)
        // A second reader (the other process) sees the same records.
        let other = UploadInbox(root: inbox.root)
        #expect(Set(other.all().map(\.id)) == [first.id, second.id])
        #expect(other.item(first.id)?.state == .accepted)
        #expect(other.item(first.id)?.knownMaxBookID == 35)
        #expect(other.item(second.id)?.target == .addFormat(bookID: 7))

        inbox.removeFiles(first.id)
        #expect(!FileManager.default.fileExists(atPath: inbox.stagedFile(first).path))
        #expect(inbox.item(first.id) != nil, "the record stays for the list")
        inbox.remove(second.id)
        #expect(inbox.all().map(\.id) == [first.id])
        inbox.removeAll()
        #expect(inbox.all().isEmpty)
    }

    @Test func aFailedUploadKeepsItsFileForRetry() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = UploadInbox(root: root.appendingPathComponent("inbox"))
        let source = root.appendingPathComponent("Book.epub")
        try Data("book".utf8).write(to: source)
        let item = try inbox.stage(source, target: .newBook, origin: .app)
        try Data("body".utf8).write(to: inbox.bodyURL(for: item.id))

        let uploader = BackgroundUploader(identifier: "test", appGroup: nil, inbox: inbox, cookieStorage: nil, background: false)
        let session = URLSession(configuration: .ephemeral)
        let task = session.uploadTask(with: URLRequest(url: URL(string: "http://127.0.0.1:9/upload")!), fromFile: inbox.bodyURL(for: item.id))
        task.taskDescription = item.id.uuidString
        uploader.urlSession(session, task: task, didCompleteWithError: URLError(.networkConnectionLost))

        guard case .failed = inbox.item(item.id)?.state else {
            Issue.record("expected a failure: \(String(describing: inbox.item(item.id)?.state))")
            return
        }
        #expect(FileManager.default.fileExists(atPath: inbox.stagedFile(item).path), "Retry needs the staged file")
        #expect(!FileManager.default.fileExists(atPath: inbox.bodyURL(for: item.id).path), "the request body is rebuilt on retry")
        session.invalidateAndCancel()
    }

    @Test func streamedBodyMatchesTheClientsMultipartEncoding() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        // More than one chunk, so the chunked copy is exercised.
        let payload = Data((0..<(MultipartFileWriter.chunkSize * 2 + 123)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let file = root.appendingPathComponent("book.pdf")
        try payload.write(to: file)
        let body = root.appendingPathComponent("body")
        for target in [UploadTarget.newBook, .addFormat(bookID: 42)] {
            let size = try MultipartFileWriter.write(file: file, fileName: "Bo\"ok.pdf", target: target, boundary: "b-1", to: body)
            var form = MultipartForm(boundary: "b-1")
            for (name, value) in target.fields { form.add(name, value) }
            form.addFile(target.fileField, filename: "Bo\"ok.pdf", contentType: "application/pdf", data: payload)
            let written = try Data(contentsOf: body)
            #expect(written == form.encoded())
            #expect(size == Int64(written.count))
        }
    }

    @Test func answersAreUnderstood() {
        func parse(_ json: String, status: Int = 200) -> UploadAnswer {
            UploadAnswer.parse(status: status, body: Data(json.utf8))
        }
        #expect(parse(#"{"location": "/tasks"}"#) == .accepted)
        #expect(parse(#"{"location": "/admin/book/3042"}"#) == .formatAdded(bookID: 3042))
        #expect(parse(#"{"location": "/"}"#) == .refused(UploadAnswer.genericRefusal))
        guard case .refused(let forbidden) = parse("", status: 403) else { Issue.record("403"); return }
        #expect(forbidden.contains("upload permission"))
        guard case .refused(let login) = UploadAnswer.parse(status: 302, body: Data(), redirectLocation: "/login?next=%2Fupload") else {
            Issue.record("302"); return
        }
        #expect(login.contains("sign in"))
        guard case .refused(let page) = parse(#"<form><input name="username"><input name="password"></form>"#) else {
            Issue.record("login page"); return
        }
        #expect(page.contains("sign in"))
    }

    @Test func minimalEPUBIsAValidZip() throws {
        let data = MinimalEPUB.make(title: "Colophon Test & Co", author: "Test Author")
        #expect(data.prefix(4) == Data([0x50, 0x4b, 0x03, 0x04]))
        // The first entry is the uncompressed mimetype, as EPUB requires.
        #expect(String(decoding: data[30..<38], as: UTF8.self) == "mimetype")
        #expect(String(decoding: data[38..<58], as: UTF8.self) == "application/epub+zip")
        #expect(StoredZip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        #if os(macOS)
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("test.epub")
        try data.write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-tq", file.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(process.terminationStatus == 0, "\(output)")
        #endif
    }
}
