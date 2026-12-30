import Foundation

/// Fields `POST /ajax/editbooks/<field>` accepts (API_NOTES §5.1), with their route names.
/// `is_archived` and `read_status` are deliberately missing: they toggle (use the set-to-value
/// helpers built on the toggle routes instead).
public enum BookField: String, Sendable, CaseIterable, Hashable {
    case title
    case titleSort = "sort"
    case authors
    case authorSort = "author_sort"
    case series
    case seriesIndex = "series_index"
    case tags
    case publishers
    case languages
    case comments
    case rating
}

/// The per-account state fields of `/ajax/editbooks/<field>` (API_NOTES §5.1). They are not
/// `BookField`s: on CWA 4.0.8 they toggle rather than set (see `CWAClient.editBookState`).
public enum BookStateField: String, Sendable, CaseIterable {
    case readStatus = "read_status"
    case isArchived = "is_archived"
}

/// The answer to a single-field edit.
public struct FieldEditResult: Sendable, Equatable {
    /// The value as the server stored it (`newValue`), `nil` when the server answered with an
    /// empty body (it does for an unchanged title).
    public var newValue: String?

    public init(newValue: String?) {
        self.newValue = newValue
    }
}

/// An image file for the edit form's `btn-upload-cover` field.
public struct CoverImage: Sendable, Equatable {
    public var data: Data
    public var filename: String
    public var contentType: String

    public init(data: Data, filename: String = "cover.jpg", contentType: String = "image/jpeg") {
        self.data = data
        self.filename = filename
        self.contentType = contentType
    }
}

/// A full edit-form post (`POST /admin/book/<id>`). Build it with `FullFormProtector.plan`, never
/// by hand: the form rewrites every field it is sent and resets the ones it is not.
public struct EditFormSubmission: Sendable, Equatable {
    public var bookID: Int
    /// Every field in form order (no `csrf_token`: the session sends the token as a header, which
    /// stays valid across a token refresh; no `detail_view`, so the answer carries the flashes).
    public var fields: [FormField]
    public var cover: CoverImage?
    /// The form the fields came from, when the server is sent only what differs from it (CWA 5).
    public var original: BookEditForm?

    public init(bookID: Int, fields: [FormField], cover: CoverImage? = nil) {
        self.bookID = bookID
        self.fields = fields
        self.cover = cover
    }

    public func value(of name: String) -> String? {
        fields.first { $0.name == name }?.value
    }
}

/// What the server said about a full edit-form post.
public struct EditFormResponse: Sendable, Equatable {
    /// Flash messages from the answer (or from the page it redirected to).
    public var flashes: [FlashMessage]

    public init(flashes: [FlashMessage]) {
        self.flashes = flashes
    }

    /// "Metadata successfully updated" was shown.
    public var reportedSuccess: Bool {
        flashes.contains { $0.category == .success }
    }

    /// Error flashes (`danger`), e.g. a refused cover.
    public var errors: [String] {
        flashes.filter { $0.category == .danger }.map(\.text)
    }

    /// Warning flashes, e.g. an invalid language or an overwritten identifier.
    public var warnings: [String] {
        flashes.filter { $0.category == .warning }.map(\.text)
    }
}

extension CWAClient {
    // MARK: - Request builders (pure, unit-tested)

    /// `POST /ajax/editbooks/<field>` with `pk` and `value`.
    /// - Parameter recomputeSort: for `authors`, whether the server recomputes the author sort
    ///   (`checkA=true`); for `title`, whether it recomputes the title sort (`checkT`). Ignored
    ///   for other fields.
    public static func editFieldRequest(_ field: BookField, bookID: Int, value: String, recomputeSort: Bool = true,
                                        product: ServerProduct = .cwa) -> HTTPRequest {
        var flags: [(String, Bool)] = []
        switch field {
        case .authors: flags.append(("checkA", recomputeSort))
        case .title: if !recomputeSort { flags.append(("checkT", false)) }
        default: break
        }
        return HTTPRequest(method: .post, path: "/ajax/editbooks/\(field.rawValue)",
                           body: editBody(bookID: bookID, value: value, flags: flags, product: product), expects: .json)
    }

    /// CWA takes a form with one book id; Calibre-Web takes JSON with a list of them.
    private static func editBody(bookID: Int, value: String, flags: [(String, Bool)] = [], product: ServerProduct) -> RequestBody {
        guard product == .calibreWeb else {
            return .form([FormField("pk", String(bookID)), FormField("value", value)]
                + flags.map { FormField($0.0, $0.1 ? "true" : "false") })
        }
        var object: [String: Any] = ["pk": [bookID], "value": value]
        for (name, on) in flags { object[name] = on }
        // Only strings, integers and booleans: encoding cannot fail.
        let data: Data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return RequestBody.json(data)
    }

    /// `POST /ajax/editbooks/custom_column_<n>`.
    public static func editCustomColumnRequest(key: String, bookID: Int, value: String, product: ServerProduct = .cwa) -> HTTPRequest {
        HTTPRequest(method: .post, path: "/ajax/editbooks/\(key)",
                    body: editBody(bookID: bookID, value: value, product: product), expects: .json)
    }

    /// `POST /ajax/toggleread/<id>` (flips the account's read state).
    public static func toggleReadRequest(bookID: Int) -> HTTPRequest {
        HTTPRequest(method: .post, path: "/ajax/toggleread/\(bookID)", expects: .any)
    }

    /// `POST /ajax/togglearchived/<id>` (flips the account's archived state).
    public static func toggleArchivedRequest(bookID: Int) -> HTTPRequest {
        HTTPRequest(method: .post, path: "/ajax/togglearchived/\(bookID)", expects: .any)
    }

    /// The multipart full-form post.
    public static func editFormRequest(_ submission: EditFormSubmission, boundary: String = "colophon-" + UUID().uuidString) -> HTTPRequest {
        var form = MultipartForm(boundary: boundary)
        for field in submission.fields {
            form.add(field.name, field.value)
        }
        if let cover = submission.cover {
            form.addFile("btn-upload-cover", filename: cover.filename, contentType: cover.contentType, data: cover.data)
        }
        return HTTPRequest(method: .post, path: "/admin/book/\(submission.bookID)", body: .multipart(form), expects: .html)
    }

    // MARK: - Single-field edits

    /// Changes one field through `/ajax/editbooks/<field>` (edit role).
    ///
    /// Throws `rejected` for a `success: false` answer, `forbidden` without the edit role, and
    /// `server(500, …)` for the server's crashes (a description added to a book that had none
    /// is saved *and* answered with 500: callers must re-read the book rather than trust this).
    /// Never retried here: callers verify by re-reading.
    public func editField(_ field: BookField, bookID: Int, value: String, recomputeSort: Bool = true) async throws -> FieldEditResult {
        if usesJSONAPI { return try await apiEditField(field, bookID: bookID, value: value, recomputeSort: recomputeSort) }
        let response = try await sendEdit { product in
            Self.editFieldRequest(field, bookID: bookID, value: value, recomputeSort: recomputeSort, product: product)
        }
        return try FieldEditParser().parse(response.body)
    }

    /// Changes one custom column (no server-side validation: validate before calling).
    public func editCustomColumn(key: String, bookID: Int, value: String) async throws -> FieldEditResult {
        if usesJSONAPI { return try await apiEditCustomColumn(key: key, bookID: bookID, value: value) }
        let response = try await sendEdit { product in
            Self.editCustomColumnRequest(key: key, bookID: bookID, value: value, product: product)
        }
        return try FieldEditParser().parse(response.body)
    }

    /// `POST /ajax/editbooks/read_status` or `is_archived` with an explicit value: the fallback for
    /// a server without the toggle routes. On CWA 4.0.8 these routes toggle on "False" (and
    /// `read_status` marks a never-read book read whatever is sent), so callers send a value only
    /// when the current state differs from it; then a toggling and a value-setting server end
    /// in the same state.
    public func editBookState(_ field: BookStateField, bookID: Int, value: Bool) async throws {
        if usesJSONAPI { return try await apiSetState(field, bookID: bookID, value: value) }
        _ = try await sendEdit { product in Self.editBookStateRequest(field, bookID: bookID, value: value, product: product) }
    }

    /// Sends a one-field edit in the encoding of the server's product. A server that has not been
    /// identified yet is taken for CWA; Calibre-Web refuses that form with 415 before its route
    /// changes anything, so the same edit can safely be sent again as JSON.
    private func sendEdit(_ request: (ServerProduct) -> HTTPRequest) async throws -> HTTPResponse {
        let product = session.capabilityBox.product
        do {
            return try await session.send(request(product))
        } catch CWAError.server(status: 415, message: _) where product != .calibreWeb {
            let response = try await session.send(request(.calibreWeb))
            session.capabilityBox.product = .calibreWeb
            return response
        }
    }

    /// The request for `editBookState`.
    public static func editBookStateRequest(_ field: BookStateField, bookID: Int, value: Bool, product: ServerProduct = .cwa) -> HTTPRequest {
        HTTPRequest(method: .post, path: "/ajax/editbooks/\(field.rawValue)",
                    body: editBody(bookID: bookID, value: value ? "True" : "False", product: product), expects: .any)
    }

    /// Flips the read state. Prefer a set-to-value helper that reads the current state first.
    public func toggleRead(bookID: Int) async throws {
        if usesJSONAPI { return try await apiToggleState(.readStatus, bookID: bookID) }
        _ = try await session.send(Self.toggleReadRequest(bookID: bookID))
    }

    /// Flips the archived state. Prefer a set-to-value helper that reads the current state first.
    public func toggleArchived(bookID: Int) async throws {
        if usesJSONAPI { return try await apiToggleState(.isArchived, bookID: bookID) }
        _ = try await session.send(Self.toggleArchivedRequest(bookID: bookID))
    }

    // MARK: - Full form

    /// Posts the full edit form. The server answers with the re-rendered form and its flashes,
    /// or with a redirect (a database error, an unavailable book), in which case the flashes are
    /// read from the page it redirected to. Error flashes are returned, not thrown: the caller
    /// verifies the book's state either way.
    public func submitEditForm(_ submission: EditFormSubmission) async throws -> EditFormResponse {
        if usesJSONAPI { return try await apiSubmitEditForm(submission) }
        let response = try await session.send(Self.editFormRequest(submission))
        if response.isRedirect, let location = response.header("location") {
            return EditFormResponse(flashes: try await flashes(atRedirect: location))
        }
        let page = try HTMLPageParser().parse(response.bodyText)
        return EditFormResponse(flashes: page.flashMessages)
    }

    // MARK: - Reading one book back

    /// The listing row of one book. `/ajax/listbooks` has no id filter, so this searches by each
    /// title hint (the search matches title substrings; a hint should be the book's current
    /// title, or the old and new titles after a rename) and falls back to paging through the
    /// whole listing. `nil` when the server does not list the book.
    public func book(id: Int, titleHints: [String]) async throws -> RemoteBook? {
        if usesJSONAPI { return try await apiListedBook(id) }
        var tried = Set<String>()
        for hint in titleHints {
            let term = String(hint.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
            guard !term.isEmpty, tried.insert(term.lowercased()).inserted else { continue }
            let page = try await listBooks(offset: 0, limit: 1_000, search: term)
            if let found = page.books.first(where: { $0.id == id }) {
                return page.dateAddedIsLastModified ? try await withDateAdded(found) : found
            }
        }
        var offset = 0
        while true {
            let page = try await listBooks(offset: offset, limit: Self.listPageSize)
            if let found = page.books.first(where: { $0.id == id }) { return found }
            if page.books.isEmpty { return nil }
            offset += page.books.count
            if offset >= page.total { return nil }
        }
    }

    /// The server's current state of one book: listing row, `/ajax/book` details and, when
    /// `includeForm` is set, the edit form (identifiers, exact publication date; edit role).
    /// Throws `rejected` when the server does not list the book.
    public func snapshot(bookID: Int, titleHints: [String], includeForm: Bool) async throws -> BookSnapshot {
        if usesJSONAPI { return try await apiSnapshot(bookID, includeForm: includeForm) }
        guard let listing = try await book(id: bookID, titleHints: titleHints) else {
            throw CWAError.rejected("The book is no longer on the server.")
        }
        // A server without `/ajax/book` (observed by the capability probe) gives details on
        // the book page instead (no publication date or modification time there).
        async let details = capabilities.bookDetailsRoute == false
            ? pageDetails(bookID: bookID) : bookDetails(uuid: listing.uuid)
        async let form: BookEditForm? = includeForm ? editForm(bookID: bookID) : nil
        return BookSnapshot(listing: listing, details: try await details, form: try await form)
    }

    // MARK: - Helpers

    /// Follows a redirect with a GET to collect the flash messages the server queued for it.
    func flashes(atRedirect location: String) async throws -> [FlashMessage] {
        let path = Self.routePath(ofLocation: location, configuration: configuration)
        let page = try await session.send(HTTPRequest(path: path, expects: .html))
        return try HTMLPageParser().parse(page.bodyText).flashMessages
    }

    /// The route path (below the base path, without query) of a `Location` header.
    static func routePath(ofLocation location: String, configuration: ServerConfiguration) -> String {
        let path: String
        if let url = URL(string: location), url.host != nil {
            path = url.path
        } else {
            path = String(location.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "/")
        }
        let route = configuration.routePath(ofServerPath: path)
        return route.isEmpty ? "/" : route
    }
}

/// Parses `/ajax/editbooks` answers: `{"success": true, "newValue": …}`, `{"success": false,
/// "msg": …}`, or an empty body (unchanged title, toggles, some custom columns).
public struct FieldEditParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> FieldEditResult {
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) {
            return FieldEditResult(newValue: nil)
        }
        let object = try JSONObject.decode(data, context: "editbooks")
        if object.bool("success") == false {
            throw CWAError.rejected(object.string("msg") ?? "The server refused the change.")
        }
        return FieldEditResult(newValue: object.string("newValue"))
    }
}
