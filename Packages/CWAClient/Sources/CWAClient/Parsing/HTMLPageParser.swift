import Foundation
import SwiftSoup

/// A flash message CWA renders into a page as `<div id="flash_<category>">`.
public struct FlashMessage: Sendable, Equatable {
    public enum Category: String, Sendable {
        case success, info, warning, danger
    }

    public var category: Category
    public var text: String

    public init(category: Category, text: String) {
        self.category = category
        self.text = text
    }
}

/// The parts of any CWA layout page the client needs: CSRF token, flash messages, whether it
/// is the login page, and the role markers in the navigation.
///
/// Anchors are element ids and input names (stable across CWA 4.x themes), never CSS classes.
public struct HTMLPageParser: Sendable {
    public init() {}

    /// Parses a page. Throws `CWAError.decoding` only when the HTML cannot be parsed at all.
    public func parse(_ html: String) throws -> ParsedPage {
        let document: Document
        do {
            document = try SwiftSoup.parse(html)
        } catch {
            throw CWAError.decoding("HTML: \(error)")
        }
        return ParsedPage(document: document, source: html)
    }
}

/// A parsed CWA page.
public struct ParsedPage: @unchecked Sendable {
    // SwiftSoup's Document is a reference type; ParsedPage is only read after parsing.
    let document: Document
    let source: String

    /// The first `input[name=csrf_token]` value, if any.
    public var csrfToken: String? {
        guard let input = try? document.select("input[name=csrf_token]").first(),
              let value = try? input.attr("value"), !value.isEmpty
        else { return nil }
        return value
    }

    /// The layout's `<html lang>`: CWA writes the signed-in account's locale there
    /// (`current_user.locale`, e.g. "de", "pt_BR"); `nil` when absent.
    public var pageLanguage: String? {
        guard let html = try? document.select("html").first(),
              let lang = try? html.attr("lang").trimmingCharacters(in: .whitespaces), !lang.isEmpty
        else { return nil }
        return lang
    }

    /// All flash messages on the page, in document order.
    public var flashMessages: [FlashMessage] {
        guard let elements = try? document.select("div[id^=flash_]") else { return [] }
        return elements.compactMap { element -> FlashMessage? in
            guard let id = try? element.attr("id"),
                  let category = FlashMessage.Category(rawValue: String(id.dropFirst("flash_".count)))
            else { return nil }
            // Drop the dismiss button's "×".
            let text = ((try? element.text()) ?? "")
                .replacingOccurrences(of: "×", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : FlashMessage(category: category, text: text)
        }
    }

    /// True when the page is CWA's login form (username + password inputs inside a form that
    /// posts to `/login`). Used to detect a lost session on HTML routes.
    public var isLoginPage: Bool {
        guard let forms = try? document.select("form") else { return false }
        return forms.contains { form in
            let hasUser = (try? form.select("input[name=username]").isEmpty()) == false
            let hasPassword = (try? form.select("input[name=password]").isEmpty()) == false
            return hasUser && hasPassword
        }
    }

    /// The `<title>` text.
    public var title: String {
        (try? document.title()) ?? ""
    }

    /// Role markers in the shared layout (navigation and the `window.cwaUserData` script).
    /// Delete and download rights are only visible on a book page; see `bookPageRoles`.
    public var layoutRoles: LayoutRoles {
        let isAdmin = (try? document.getElementById("top_admin")) != nil
        let canUpload = (try? document.getElementById("btn-upload")) != nil
        let canEdit: Bool? = Self.scriptFlag("canEditBooks", in: source)
        let hasLayout = (try? document.getElementById("top_user")) != nil
            || source.contains("window.cwaUserData")
        return LayoutRoles(isAdmin: isAdmin, canUpload: canUpload, canEdit: canEdit, isLayoutPage: hasLayout)
    }

    /// Role markers on a book detail page (`/book/<id>`).
    public var bookPageRoles: BookPageRoles {
        let canDelete = (try? document.getElementById("delete_confirm")) != nil
        // A book file's link is /download/<id>/<format>/…; the sidebar's "Downloaded Books"
        // (/download/stored/) is on every page, download role or not.
        let downloadLinks = ((try? document.select("a[href*=/download/]").array()) ?? []).filter { link in
            guard let href = try? link.attr("href") else { return false }
            return href.range(of: #"/download/[0-9]+/"#, options: .regularExpression) != nil
        }.count
        let hasEditButton = (try? document.getElementById("edit_book")) != nil
        return BookPageRoles(canDelete: canDelete, canDownload: downloadLinks > 0, hasEditButton: hasEditButton)
    }

    /// The account's e-reader addresses from `/me` (`input[name=kindle_mail]`), comma-separated on the server.
    public var eReaderAddresses: [String] {
        guard let input = try? document.select("input[name=kindle_mail]").first(),
              let value = try? input.attr("value")
        else { return [] }
        return value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Reads `window.cwaUserData.<name> = true|false;` from inline script.
    static func scriptFlag(_ name: String, in source: String) -> Bool? {
        guard let range = source.range(of: "window.cwaUserData.\(name)") else { return nil }
        let tail = source[range.upperBound...].prefix(40)
        guard let equals = tail.firstIndex(of: "=") else { return nil }
        let value = tail[tail.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("true") { return true }
        if value.hasPrefix("false") { return false }
        return nil
    }
}

/// Roles visible in the layout of any logged-in page.
public struct LayoutRoles: Sendable, Equatable {
    public var isAdmin: Bool
    public var canUpload: Bool
    /// `nil` when the page did not carry the `cwaUserData` script.
    public var canEdit: Bool?
    /// False when the page does not look like a CWA layout page at all.
    public var isLayoutPage: Bool
}

/// Roles visible on a book detail page.
public struct BookPageRoles: Sendable, Equatable {
    public var canDelete: Bool
    public var canDownload: Bool
    /// The "Edit" button (`id="edit_book"`), rendered for the edit role. Only CWA 3.x book pages
    /// have it; 4.x pages do not (their layout carries `canEditBooks` instead).
    public var hasEditButton: Bool = false
}
