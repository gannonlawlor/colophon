import Foundation
import Testing
@testable import CWAClient

@Suite("HTML parsers")
struct HTMLParserTests {
    @Test func loginPage() throws {
        let page = try HTMLPageParser().parse(try Fixtures.text("auth/login_get.html"))
        #expect(page.csrfToken == "<REDACTED_CSRF>")
        #expect(page.isLoginPage)
        #expect(page.layoutRoles.canEdit == false)
        #expect(!page.layoutRoles.isAdmin)
    }

    @Test func editorProfilePage() throws {
        let page = try HTMLPageParser().parse(try Fixtures.text("send/me_editor.html"))
        #expect(page.csrfToken != nil)
        #expect(!page.isLoginPage)
        let roles = page.layoutRoles
        #expect(roles.isLayoutPage)
        #expect(!roles.isAdmin)
        #expect(roles.canUpload)
        #expect(roles.canEdit == true)
        #expect(page.eReaderAddresses == ["editor-reader@example.invalid"])
        #expect(page.flashMessages.first?.category == .info)
    }

    @Test func adminBookPage() throws {
        let page = try HTMLPageParser().parse(try Fixtures.text("bookdata/book_detail_pride.html"))
        #expect(page.layoutRoles.isAdmin)
        #expect(page.bookPageRoles == BookPageRoles(canDelete: true, canDownload: true))
    }

    @Test func editorBookPage() throws {
        let page = try HTMLPageParser().parse(try Fixtures.text("send/book_detail_editor.html"))
        #expect(!page.layoutRoles.isAdmin)
        #expect(page.bookPageRoles == BookPageRoles(canDelete: false, canDownload: true))
    }

    @Test func flashMessages() throws {
        let html = """
        <html><body><div id="flash_danger" class="alert">Wrong Username or Password
        <button type="button" class="close">&times;</button></div>
        <div id="flash_success">Metadata successfully updated</div></body></html>
        """
        let page = try HTMLPageParser().parse(html)
        #expect(page.flashMessages == [
            FlashMessage(category: .danger, text: "Wrong Username or Password"),
            FlashMessage(category: .success, text: "Metadata successfully updated"),
        ])
    }

    @Test func errorPageIsNotLogin() throws {
        let page = try HTMLPageParser().parse(try Fixtures.text("auth/login_post_no_csrf.html"))
        #expect(!page.isLoginPage)
        #expect(page.csrfToken == nil)
        #expect(page.title.contains("400"))
    }

    @Test func editForm() throws {
        let form = try EditFormParser().parse(try Fixtures.text("editform/admin_book_pride.html"), bookID: 2)
        #expect(form.identifiers == [
            BookIdentifier(type: "goodreads", value: "1885"),
            BookIdentifier(type: "isbn", value: "9780141439518"),
            BookIdentifier(type: "uri", value: "http://www.gutenberg.org/1342"),
        ])
        #expect(form.value(of: "title") == "Pride and Prejudice")
        #expect(form.value(of: "pubdate") == "1813-01-28")
        #expect(form.value(of: "rating") == "5")
        #expect(form.value(of: "comments")?.hasPrefix("<p>Elizabeth Bennet") == true)
        #expect(form.value(of: "detail_view") == "on")
        #expect(form.value(of: "btn-upload-cover") == nil, "file inputs are not submitted")
        #expect(form.value(of: "custom_column_1") == "Happy")
        #expect(form.customColumns.map(\.label) == ["Mood", "Times Read", "Genre"])
        #expect(form.customColumns.first?.kind == .enumeration(options: ["Happy", "Sad", "Tense"]))
        #expect(form.customColumns[1].kind == .integer)
        #expect(form.customColumns[2].kind == .text)
    }

    /// Phase 5 seed: one column of every type CWA exposes, all set on Dracula.
    @Test func editFormCustomColumnKinds() throws {
        let form = try EditFormParser().parse(try Fixtures.text("editform/admin_book_dracula.html"), bookID: 19)
        let kinds = Dictionary(uniqueKeysWithValues: form.customColumns.map { ($0.label, $0.kind) })
        #expect(form.customColumns.map(\.key) == (1...9).map { "custom_column_\($0)" })
        #expect(kinds["Mood"] == .enumeration(options: ["Happy", "Sad", "Tense"]))
        #expect(kinds["Times Read"] == .integer)
        #expect(kinds["Genre"] == .text)
        #expect(kinds["Finished"] == .bool)
        #expect(kinds["Price"] == .decimal)
        #expect(kinds["Acquired"] == .date)
        #expect(kinds["Notes"] == .comments)
        #expect(kinds["My Rating"] == .rating)
        #expect(kinds["Source"] == .text)
        #expect(form.value(of: "custom_column_4") == "True")
        #expect(form.value(of: "custom_column_6") == "2024-10-31")
        #expect(form.value(of: "custom_column_7") == "<p>Read in <b>one</b> sitting.</p>")
        #expect(form.value(of: "custom_column_8") == "4.5")
        #expect(form.value(of: "custom_column_3") == "Horror, Epistolary")
        #expect(form.customColumns.first { $0.label == "Mood" }?.number == 1)
    }

    @Test func editFormMissing() throws {
        #expect(throws: CWAError.unsupportedServer("edit form book_edit_frm not found")) {
            try EditFormParser().parse(try Fixtures.text("send/me_editor.html"), bookID: 2)
        }
    }
}
