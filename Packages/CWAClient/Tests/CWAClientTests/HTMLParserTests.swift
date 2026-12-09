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
        #expect(form.customColumns[1].kind == .number)
        #expect(form.customColumns[2].kind == .text)
    }

    @Test func editFormMissing() throws {
        #expect(throws: CWAError.unsupportedServer("edit form book_edit_frm not found")) {
            try EditFormParser().parse(try Fixtures.text("send/me_editor.html"), bookID: 2)
        }
    }
}
