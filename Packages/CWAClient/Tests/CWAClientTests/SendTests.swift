import Foundation
import Testing
@testable import CWAClient

@Suite("send to e-reader")
struct SendTests {
    let parser = EReaderSendParser()

    @Test func bookPageWithSMTPListsTheFormats() throws {
        let one = try parser.parseBookPage(try Fixtures.text("send/book_detail_editor_smtp_2.html"), bookID: 2)
        #expect(one.options == [EReaderSendOption(format: "epub", convert: 0, label: "Send Epub to eReader")])
        #expect(one.addresses == ["editor-reader@example.invalid"])
        let two = try parser.parseBookPage(try Fixtures.text("send/book_detail_editor_smtp_18.html"), bookID: 18)
        #expect(two.options.map(\.format) == ["epub", "pdf"])
    }

    /// CWA 4.0.8 shows the send dialog whether or not SMTP is configured; only sending tells.
    @Test func bookPageWithoutSMTPStillListsTheFormats() throws {
        let page = try parser.parseBookPage(try Fixtures.text("send/book_detail_editor.html"), bookID: 2)
        #expect(page.options.map(\.format) == ["epub"])
    }

    @Test func calibreWebSendLinksAreReadToo() throws {
        let html = """
        <div><a class="postAction" data-href="/send/7/epub/0">Send epub to eReader</a>
        <a class="postAction" data-href="/send/7/epub/1">Convert mobi to epub and send</a>
        <a data-href="/send/8/pdf/0">other book</a></div>
        """
        let page = try parser.parseBookPage(html, bookID: 7)
        #expect(page.options == [
            EReaderSendOption(format: "epub", convert: 0, label: "Send epub to eReader"),
            EReaderSendOption(format: "epub", convert: 1, label: "Convert mobi to epub and send"),
        ])
    }

    @Test func profileGivesAddressesAndKoboMode() throws {
        let settings = try parser.parseProfile(try Fixtures.text("send/me_editor.html"))
        #expect(settings.ereaderAddresses == ["editor-reader@example.invalid"])
        #expect(settings.kobo == .unavailable, "Kobo sync is off on the test server")
        let both = try parser.parseProfile("""
        <form><input name="kindle_mail" value="a@kindle.com, b@kindle.com">
        <input type="checkbox" name="kobo_only_shelves_sync" checked></form>
        """)
        #expect(both.ereaderAddresses == ["a@kindle.com", "b@kindle.com"])
        #expect(both.kobo == .selectedShelves)
        let whole = try parser.parseProfile(#"<input name="kindle_mail" value=""><input type="checkbox" name="kobo_only_shelves_sync">"#)
        #expect(whole.ereaderAddresses.isEmpty)
        #expect(whole.kobo == .wholeLibrary)
        #expect(throws: CWAError.self) { try parser.parseProfile("<html></html>") }
    }

    @Test func sendAnswersAreQueuedOrRefused() throws {
        let summary = try JSONSerialization.jsonObject(with: try Fixtures.data("send/summary.json")) as? [String: Any]
        func answer(_ key: String) throws -> EReaderSendResponse {
            let json = (summary?[key] as? [String: Any])?["json"] ?? []
            return try parser.parseSendResponse(try JSONSerialization.data(withJSONObject: json))
        }
        #expect(try answer("send_smtp_unconfigured") == .refused("Please configure the SMTP mail settings first..."))
        #expect(try answer("send_with_fake_smtp") == .queued("Success! Book queued for sending to editor-reader@example.invalid"))
        #expect(try answer("send_probe_without_ereader_address") == .refused("Oops! Please update your profile with a valid eReader Email."))
        #expect(throws: CWAError.self) { try parser.parseSendResponse(Data("[]".utf8)) }
    }

    @Test func taskListFollowsTheEmailTask() throws {
        let summary = try JSONSerialization.jsonObject(with: try Fixtures.data("send/summary.json")) as? [String: Any]
        let json = (summary?["emailstat_editor_after"] as? [String: Any])?["json"] ?? []
        let tasks = try parser.parseTasks(try JSONSerialization.data(withJSONObject: json))
        let mail = try #require(tasks.first { $0.isEmail })
        #expect(mail.bookID == 2)
        #expect(mail.state == .failed)
        #expect(mail.error == "Socket Error sending e-mail: Connection refused")
        #expect(mail.message == "E-mail: Pride and Prejudice send to eReader")
        #expect(mail.user == "editor")
        let upload = try parser.parseTasks(Data(#"[{"task_id":"u","user":"admin","taskMessage":"Upload: done","stat":3,"error":null}]"#.utf8))
        #expect(upload.first?.state == .finished)
        #expect(upload.first?.isEmail == false)
        #expect(EReaderSendParser.state(0) == .waiting)
        #expect(EReaderSendParser.state(2) == .running)
    }

    @Test func sendRequestShape() {
        let request = CWAClient.sendToEReaderRequest(bookID: 2, format: "EPUB", convert: 0)
        #expect(request.method == .post)
        #expect(request.path == "/send/2/epub/0")
        #expect(request.headers["X-Requested-With"] == "XMLHttpRequest")
    }
}
