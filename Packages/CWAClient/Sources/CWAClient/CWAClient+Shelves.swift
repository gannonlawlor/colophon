import Foundation
import SwiftSoup

/// What the account may set when it creates a shelf, read from `GET /shelf/create`.
public struct ShelfFormOptions: Sendable, Equatable {
    /// The "Share with Everyone" checkbox is shown only to accounts with the edit-shelves role,
    /// which is also what editing *any* public shelf needs (API_NOTES §8.2).
    public var canEditPublicShelves: Bool
    /// The Kobo-sync checkbox is shown only when the server has Kobo sync on and the account
    /// syncs selected shelves only.
    public var offersKoboSync: Bool

    public init(canEditPublicShelves: Bool, offersKoboSync: Bool) {
        self.canEditPublicShelves = canEditPublicShelves
        self.offersKoboSync = offersKoboSync
    }
}

/// A shelf's settings as its edit form shows them (`GET /shelf/edit/<id>`).
public struct ShelfSettings: Sendable, Equatable {
    public var name: String
    public var isPublic: Bool
    /// `nil` when the form has no Kobo-sync checkbox.
    public var koboSync: Bool?
    /// Whether the form offered the public checkbox at all.
    public var offersPublic: Bool
    /// Every other field of the form with its current value, sent back unchanged. NextGen has a
    /// marker without which it ignores a cleared public checkbox, and an "Expose this shelf in my
    /// OPDS feed" checkbox that a form without it would clear.
    public var otherFields: [FormField] = []

    public init(name: String, isPublic: Bool, koboSync: Bool?, offersPublic: Bool = true) {
        self.name = name
        self.isPublic = isPublic
        self.koboSync = koboSync
        self.offersPublic = offersPublic
    }
}

/// The result of adding a book to a shelf or removing it.
public enum ShelfMembershipResult: Sendable, Equatable {
    /// The server changed the membership (204).
    case changed
    /// The book was already in the requested state (400 "already part", 410 "already removed").
    case alreadyInState
}

extension CWAClient {
    // MARK: - Request builders

    static let xhrHeaders = ["X-Requested-With": "XMLHttpRequest"]

    /// The XHR answer for a book already on the shelf. CWA returns this text untranslated
    /// (`cps/shelf.py`: a plain `"Book is already part of the shelf: %s"`, not `_()`), so it is the
    /// same for every account language; the other 400 answers (unknown shelf or book) differ.
    static let alreadyOnShelfMarker = "Book is already part of the shelf"

    /// `POST /shelf/add/<shelf>/<book>` as XHR (204 instead of a redirect).
    public static func addToShelfRequest(shelfID: Int, bookID: Int) -> HTTPRequest {
        HTTPRequest(method: .post, path: "/shelf/add/\(shelfID)/\(bookID)", expects: .any, headers: xhrHeaders)
    }

    /// `POST /shelf/remove/<shelf>/<book>` as XHR.
    public static func removeFromShelfRequest(shelfID: Int, bookID: Int) -> HTTPRequest {
        HTTPRequest(method: .post, path: "/shelf/remove/\(shelfID)/\(bookID)", expects: .any, headers: xhrHeaders)
    }

    /// `POST /shelf/create` or `/shelf/edit/<id>` with every field the form has. Omitting
    /// `is_public` makes a shelf private, and omitting `kobo_sync` (when Kobo sync is on) clears
    /// it, so callers send the current values back.
    public static func shelfFormRequest(path: String, settings: ShelfSettings) -> HTTPRequest {
        var fields = [FormField("title", settings.name)]
        if settings.isPublic { fields.append(FormField("is_public", "on")) }
        if settings.koboSync == true { fields.append(FormField("kobo_sync", "on")) }
        fields += settings.otherFields
        return HTTPRequest(method: .post, path: path, body: .form(fields), expects: .html)
    }

    /// `POST /shelf/delete/<id>`.
    public static func deleteShelfRequest(shelfID: Int) -> HTTPRequest {
        HTTPRequest(method: .post, path: "/shelf/delete/\(shelfID)", expects: .html)
    }

    // MARK: - Membership

    /// Adds a book to a regular shelf. Throws `forbidden` when the account may not change the
    /// shelf (another user's public shelf without the edit-shelves role) and `rejected` for an
    /// unknown shelf or book.
    public func addBook(_ bookID: Int, toShelf shelfID: Int) async throws -> ShelfMembershipResult {
        if usesJSONAPI { return try await apiAddBook(bookID, toShelf: shelfID) }
        do {
            _ = try await session.send(Self.addToShelfRequest(shelfID: shelfID, bookID: bookID))
            return .changed
        } catch CWAError.rejected(let message) where message.hasPrefix(Self.alreadyOnShelfMarker) {
            return .alreadyInState
        }
    }

    /// Removes a book from a regular shelf.
    public func removeBook(_ bookID: Int, fromShelf shelfID: Int) async throws -> ShelfMembershipResult {
        if usesJSONAPI { return try await apiRemoveBook(bookID, fromShelf: shelfID) }
        do {
            _ = try await session.send(Self.removeFromShelfRequest(shelfID: shelfID, bookID: bookID))
            return .changed
        } catch CWAError.server(let status, _) where status == 410 {
            return .alreadyInState
        }
    }

    // MARK: - Shelf management

    /// The options the create form offers this account.
    public func shelfFormOptions() async throws -> ShelfFormOptions {
        if usesJSONAPI { return try await apiShelfFormOptions() }
        let response = try await session.send(HTTPRequest(path: "/shelf/create", expects: .html))
        let form = try ShelfFormParser().parse(response.bodyText)
        return ShelfFormOptions(canEditPublicShelves: form.offersPublic, offersKoboSync: form.koboSync != nil)
    }

    /// A shelf's current settings. Throws `forbidden` when the server refuses to show the form
    /// (it redirects to the start page for a shelf the account may not edit).
    public func shelfSettings(shelfID: Int) async throws -> ShelfSettings {
        if usesJSONAPI { return try await apiShelfSettings(shelfID: shelfID) }
        let response = try await session.send(HTTPRequest(path: "/shelf/edit/\(shelfID)", expects: .html))
        if response.isRedirect { throw CWAError.forbidden }
        return try ShelfFormParser().parse(response.bodyText)
    }

    /// Creates a shelf and returns its server id. Throws `rejected` with the server's message for
    /// a duplicate name, and `forbidden` for a public shelf without the edit-shelves role.
    public func createShelf(_ settings: ShelfSettings) async throws -> Int {
        if usesJSONAPI { return try await apiCreateShelf(settings) }
        let response = try await session.send(Self.shelfFormRequest(path: "/shelf/create", settings: settings))
        return try await shelfID(afterSaving: response)
    }

    /// Renames a shelf or changes its flags. Start from `shelfSettings(shelfID:)` so fields the
    /// caller does not change keep their values.
    public func updateShelf(_ shelfID: Int, settings: ShelfSettings) async throws {
        if usesJSONAPI { return try await apiUpdateShelf(shelfID, settings: settings) }
        let response = try await session.send(Self.shelfFormRequest(path: "/shelf/edit/\(shelfID)", settings: settings))
        _ = try await self.shelfID(afterSaving: response)
    }

    /// Deletes a shelf. The server answers every delete with a redirect; a "danger" flash (by its
    /// category, not its words) means refused, and callers should still confirm by re-reading the
    /// shelf list.
    public func deleteShelf(_ shelfID: Int) async throws {
        if usesJSONAPI { return try await apiDeleteShelf(shelfID) }
        let response = try await session.send(Self.deleteShelfRequest(shelfID: shelfID))
        guard response.isRedirect, let location = response.header("location") else {
            throw CWAError.unsupportedServer("shelf delete answered \(response.statusCode) without a redirect")
        }
        // The flash is in the account's language. A "danger" flash on a delete comes from
        // `delete_shelf_helper` returning false (no such shelf, or not allowed to edit it) or, rarely,
        // a database error: all of them leave the shelf as it was. Callers re-read the shelf list.
        let flashes = try await flashes(atRedirect: location)
        if flashes.contains(where: { $0.category == .danger }) {
            throw CWAError.forbidden
        }
    }

    /// Success is a redirect to `/shelf/<id>`; anything else carries the reason in a flash.
    private func shelfID(afterSaving response: HTTPResponse) async throws -> Int {
        if response.isRedirect, let location = response.header("location") {
            let route = Self.routePath(ofLocation: location, configuration: configuration)
            let parts = route.split(separator: "/")
            if parts.count == 2, parts[0] == "shelf", let id = Int(parts[1]) { return id }
            // Every other redirect is a refusal for lack of rights ("not allowed to create a public
            // shelf", "not allowed to edit this shelf"; `cps/shelf.py` sends both to the start
            // page): told by the target, not the localized flash. Reading the flash consumes it.
            _ = try? await flashes(atRedirect: location)
            throw CWAError.forbidden
        }
        let page = try HTMLPageParser().parse(response.bodyText)
        if let error = page.flashMessages.first(where: { $0.category == .danger }) {
            throw CWAError.rejected(error.text)
        }
        throw CWAError.unsupportedServer("shelf form answered without a redirect or a message")
    }
}

/// Parses the shelf create/edit form (`shelf_edit.html`).
public struct ShelfFormParser: Sendable {
    public init() {}

    public func parse(_ html: String) throws -> ShelfSettings {
        let document: Document
        do {
            document = try SwiftSoup.parse(html)
        } catch {
            throw CWAError.decoding("HTML: \(error)")
        }
        guard let title = try? document.select("form input[name=title]").first() else {
            throw CWAError.unsupportedServer("shelf form not found")
        }
        let publicBox = try? document.select("form input[name=is_public]").first()
        let koboBox = try? document.select("form input[name=kobo_sync]").first()
        var settings = ShelfSettings(
            name: (try? title.attr("value")) ?? "",
            isPublic: publicBox?.hasAttr("checked") ?? false,
            koboSync: koboBox.map { $0.hasAttr("checked") },
            offersPublic: publicBox != nil
        )
        if let form = title.parents().first(where: { $0.tagName() == "form" }) {
            let known: Set = ["csrf_token", "title", "is_public", "kobo_sync"]
            settings.otherFields = ((try? EditFormParser.submittableFields(of: form)) ?? []).filter { !known.contains($0.name) }
        }
        return settings
    }
}
