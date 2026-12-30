import Foundation

/// Cover sizes CWA serves (API_NOTES §4.4).
public enum CoverResolution: String, Sendable, CaseIterable {
    /// 162×255 WebP.
    case small = "sm"
    /// 324×510 WebP.
    case medium = "md"
    /// 445×700 WebP.
    case large = "lg"
    /// The original JPEG.
    case original = "og"
}

/// Typed wrappers for the CWA routes the app reads. No UI, no persistence.
///
/// Create one per signed-in account. Route methods throw `CWAError` (or `CancellationError`).
/// To add a route: build an `HTTPRequest` (path, query, body, auth, expectation), send it
/// through `session.send(_:)`, and parse the body with a parser from `Parsing/`.
public struct CWAClient: Sendable {
    /// The session that carries cookies, CSRF and re-login. Exposed so Phase 3 write routes and
    /// tests can send custom requests.
    public let session: CWASession

    public var configuration: ServerConfiguration { session.configuration }

    /// Default page size for `/ajax/listbooks` (API_NOTES §4.1).
    public static let listPageSize = 500

    public init(session: CWASession) {
        self.session = session
    }

    /// Convenience initialiser with a real `URLSession` transport.
    /// - Parameter cookieStorage: persistent storage to keep the session across launches;
    ///   `nil` for an in-memory session.
    public init(
        configuration: ServerConfiguration,
        credentialProvider: (any CredentialProvider)?,
        rateLimiter: LoginRateLimiter = LoginRateLimiter(),
        cookieStorage: HTTPCookieStorage? = nil
    ) {
        self.init(session: CWASession(
            configuration: configuration,
            transport: URLSessionTransport(cookieStorage: cookieStorage),
            credentialProvider: credentialProvider,
            rateLimiter: rateLimiter
        ))
    }

    // MARK: - Identity and auth

    /// `GET /health` (no auth): the server's version. Calibre-Web has no such route: it is
    /// recognised by its pages and reported without a number (`serverInfo` reads it for an
    /// administrator). Throws `unsupportedServer` when the
    /// answer is not CWA's.
    public func serverVersion() async throws -> ServerVersion {
        let response: HTTPResponse
        do {
            response = try await session.send(HTTPRequest(path: "/health", auth: .none, expects: .json))
        } catch CWAError.server(let status, _) where status == 404 {
            if await looksLikeCalibreWeb() {
                session.capabilityBox.product = .calibreWeb
                return .calibreWebWithoutNumber
            }
            throw CWAError.unsupportedServer("no /health route (not Calibre-Web-Automated?)")
        } catch CWAError.unauthorized {
            throw CWAError.unsupportedServer("/health requires authentication (a gateway in front of CWA?)")
        }
        let raw = try HealthParser().parse(response.body)
        guard let version = ServerVersion(raw) else {
            throw CWAError.unsupportedServer("unrecognised version \(raw)")
        }
        session.capabilityBox.version = version
        return version
    }

    /// Logs in with explicit credentials (consumes one login from the rate-limit budget).
    /// The login page as a signed-out visitor sees it (`GET /login` without cookies, so the
    /// session is untouched): sign-in methods offered and whether the server can send e-mail.
    /// `nil` when the page is not a CWA login page.
    public func loginPageInfo() async throws -> LoginPageInfo? {
        if usesJSONAPI { return try await apiLoginPageInfo() }
        let response = try await session.send(HTTPRequest(path: "/login", auth: .anonymous, expects: .html))
        if let info = LoginPageInfo.parse(response.bodyText) { return info }
        // CWA 5's page is an empty web app; asked before the version was read.
        return try await apiLoginPageInfo()
    }

    public func login(_ credentials: Credentials) async throws {
        try await session.login(credentials)
    }

    /// Logs out on the server (best effort) and clears cookies.
    public func logout() async {
        await session.logout()
    }

    /// Server version and the account's permissions.
    /// - Parameter sampleBookID: a book to load `/book/<id>` for, which reveals the delete and
    ///   download roles; without it those stay `nil`.
    public func serverInfo(sampleBookID: Int? = nil) async throws -> ServerInfo {
        var version = try await serverVersion()
        if usesJSONAPI { return try await apiServerInfo(version: version) }
        let me = try await session.send(HTTPRequest(path: "/me", expects: .html))
        let mePage = try HTMLPageParser().parse(me.bodyText)
        let layout = mePage.layoutRoles
        guard layout.isLayoutPage else {
            throw CWAError.unsupportedServer("/me is not a CWA page")
        }
        var permissions = AccountPermissions(
            isAdmin: layout.isAdmin, canUpload: layout.canUpload,
            canEdit: layout.canEdit ?? layout.isAdmin, canDelete: nil, canDownload: nil
        )
        if version.product == .calibreWeb, layout.isAdmin,
           let about = try? await session.send(HTTPRequest(path: "/stats", expects: .html)),
           let known = CalibreWebDetection.version(inAboutPage: about.bodyText) {
            version = known
        }
        if let sampleBookID {
            let book = try await session.send(HTTPRequest(path: "/book/\(sampleBookID)", expects: .html))
            let roles = try HTMLPageParser().parse(book.bodyText).bookPageRoles
            permissions.canDelete = roles.canDelete
            permissions.canDownload = roles.canDownload
            // CWA 3.x layouts have no `canEditBooks` flag; its book page shows the Edit button for
            // the edit role (docs/COMPATIBILITY.md). Without either marker the account reads as
            // unable to edit (the safe side).
            if layout.canEdit == nil, roles.hasEditButton { permissions.canEdit = true }
        }
        return ServerInfo(version: version, permissions: permissions, eReaderAddresses: mePage.eReaderAddresses)
    }

    // MARK: - Library

    /// One page of `/ajax/listbooks` in the server's default order (date added, newest first).
    /// The `sort` parameter is never sent: it is buggy on CWA 4.0.8 and the app sorts locally.
    ///
    /// NextGen's and Calibre-Web's listings lack the date added; it is read separately for an
    /// unsearched page (`CWAClient+DateAdded`). A
    /// searched page keeps the modification times there (`book(id:titleHints:)` corrects its one book).
    public func listBooks(offset: Int, limit: Int = CWAClient.listPageSize, search: String? = nil) async throws -> BookListPage {
        if usesJSONAPI {
            return try await apiListBooks(offset: max(0, offset), limit: max(1, limit), search: search.flatMap { $0.isEmpty ? nil : $0 })
        }
        var query = [
            URLQueryItem(name: "offset", value: String(max(0, offset))),
            URLQueryItem(name: "limit", value: String(max(1, limit))),
        ]
        if let search, !search.isEmpty { query.append(URLQueryItem(name: "search", value: search)) }
        let response: HTTPResponse
        do {
            response = try await session.send(HTTPRequest(path: "/ajax/listbooks", query: query, expects: .json))
        } catch CWAError.server(status: 404, message: let message) {
            // Every sync starts here. A server updated to CWA 5 since its version was read has no such
            // route; the version just read then decides.
            guard try await serverVersion().usesJSONAPI else { throw CWAError.server(status: 404, message: message) }
            return try await listBooks(offset: offset, limit: limit, search: search)
        }
        var page = try ListBooksParser().parse(response.body)
        if session.capabilityBox.product == .calibreWeb { page.dateAddedIsLastModified = true }
        guard page.dateAddedIsLastModified, search?.isEmpty != false else { return page }
        return try await withDatesAdded(page, offset: max(0, offset), limit: max(1, limit))
    }

    /// `/ajax/book/<uuid>` (HTTP Basic): formats with sizes, publication date, rating and
    /// last-modified for one book. `nil` when the server does not know the uuid.
    public func bookDetails(uuid: String) async throws -> RemoteBookDetails? {
        if let id = RemoteBook.bookID(ofPlaceholderUUID: uuid) { return try await apiDetails(id) }
        let encoded = uuid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? uuid
        let response = try await sendBasic(HTTPRequest(path: "/ajax/book/\(encoded)", auth: .basic, expects: .json))
        guard let details = try BookDetailsParser().parse(response.body) else { return nil }
        // The server matches the uuid as a prefix; make sure this is the requested book.
        return details.uuid == uuid ? details : nil
    }

    /// One page of the OPDS "new" feed (HTTP Basic), newest first: formats, sizes and
    /// publication dates in bulk. Archived books are not in OPDS feeds.
    public func opdsBooks(offset: Int) async throws -> OPDSBookPage {
        try await opdsBookPage(path: "/opds/new", offset: offset)
    }

    /// The full edit form for a book (edit role): identifiers, every field, custom column definitions.
    public func editForm(bookID: Int) async throws -> BookEditForm {
        if usesJSONAPI { return try await apiEditForm(bookID) }
        let response = try await session.send(HTTPRequest(path: "/admin/book/\(bookID)", expects: .html))
        return try EditFormParser().parse(response.bodyText, bookID: bookID)
    }

    // MARK: - Shelves

    /// Regular shelves (own and public) followed by magic shelves.
    ///
    /// The OPDS indexes give the shelves (ids and kinds); their titles carry the suffixes
    /// "(Public)" and "(Magic)" translated into the account's language ("(Öffentlich)",
    /// "(Magisch)"). The exact names and the public flag are therefore taken from the layout's
    /// sidebar (`ShelfPageParser.sidebarShelves`, one light page). If the sidebar cannot be read,
    /// the feed titles are used with the English suffixes stripped (correct for English accounts;
    /// for others a public shelf then shows its suffix and reads as private).
    public func shelves() async throws -> [RemoteShelf] {
        if usesJSONAPI { return try await apiShelves() }
        // A server without Magic Shelves (`capabilities.magicShelves == false`) has no magic
        // index; asking would fail the whole shelf sync.
        guard capabilities.magicShelves != false else {
            return try await shelfIndex(path: "/opds/shelfindex", kind: .regular)
        }
        async let regular = shelfIndex(path: "/opds/shelfindex", kind: .regular)
        async let magic = shelfIndex(path: "/opds/magicshelfindex", kind: .magic)
        let feeds = try await regular + magic
        guard let sidebar = try? await htmlShelves() else { return feeds }
        // No shelves in the feeds while the sidebar shows some: one of the answers is wrong, and
        // the sync would delete every local shelf on the word of the empty one.
        if feeds.isEmpty, !sidebar.isEmpty {
            throw CWAError.unsupportedServer("the shelf feeds are empty but the sidebar lists \(sidebar.count) shelves")
        }
        return feeds.map { shelf in
            guard let named = sidebar.first(where: { $0.kind == shelf.kind && $0.id == shelf.id }) else { return shelf }
            var merged = shelf
            // Calibre-Web shortens long names in the sidebar; its feed has them whole.
            let shortened = named.name.hasSuffix("...") && shelf.name.hasPrefix(named.name.dropLast(3))
            merged.name = shortened ? shelf.name : named.name
            merged.isPublic = shelf.kind == .regular ? named.isPublic : shelf.isPublic
            merged.icon = named.icon ?? shelf.icon
            return merged
        }
    }

    /// Every book on a shelf, following the feed's pages. Archived books are omitted by the server.
    public func shelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry] {
        if usesJSONAPI { return try await apiShelfBooks(shelf) }
        let path = shelf.kind == .regular ? "/opds/shelf/\(shelf.id)" : "/opds/magicshelf/\(shelf.id)"
        var books: [OPDSBookEntry] = []
        var seen = Set<String>()
        var offset = 0
        var ended = false
        for _ in 0..<1_000 {
            let page = try await opdsBookPage(path: path, offset: offset)
            // A shelf feed holds only books. An entry without a book id must not be dropped: the
            // sync replaces the shelf's local membership with this list.
            guard page.books.count == page.entryCount else {
                throw CWAError.unsupportedServer("\(path) has \(page.entryCount - page.books.count) entries that are not books")
            }
            let fresh = page.books.filter { seen.insert($0.uuid).inserted }
            books += fresh
            // CWA turns the offset into a fractional page number and back, so an offset that is
            // not a multiple of the page size can round down and repeat entries (API_NOTES §8.5).
            // Follow rel="next" (emitted for every full page) and stop when nothing new arrives.
            guard page.hasNextLink, page.entryCount > 0, !fresh.isEmpty else { ended = true; break }
            offset += page.entryCount
        }
        guard ended else { throw CWAError.unsupportedServer("\(path) did not end") } // never a cut-off list
        return books
    }

    // MARK: - URLs

    /// `/cover/<id>/<resolution>`. Load it with `authorizedRequest(for:)`. Check `has_cover`
    /// first: a book without a cover returns a 200 SVG placeholder.
    public func coverURL(bookID: Int, resolution: CoverResolution) -> URL {
        configuration.url(for: "/cover/\(bookID)/\(resolution.rawValue)")
    }

    /// `/download/<id>/<format>` (format lower-cased, as the server requires). Session auth.
    public func downloadURL(bookID: Int, format: String) -> URL {
        configuration.url(for: "/download/\(bookID)/\(format.lowercased())")
    }

    /// A request for a server URL carrying the fixed User-Agent and custom headers.
    public func authorizedRequest(for url: URL) -> URLRequest {
        session.authorizedRequest(for: url)
    }

    // MARK: - Private

    private func shelfIndex(path: String, kind: RemoteShelf.Kind) async throws -> [RemoteShelf] {
        let response: HTTPResponse
        if kind == .magic {
            // A server without Magic Shelves (CWA before 4.0) answers the index with the catch-all
            // route's redirect to the trailing-slash path: the absence the capability probe also
            // reads (API_NOTES §14.1). This sync can run before the first probe, so it reads it too.
            do {
                response = try await sendBasic(HTTPRequest(path: path, auth: .basic, expects: .any))
            } catch CWAError.server(let status, _) where status == 404 {
                return [] // Calibre-Web
            }
            if response.isRedirect {
                guard Self.outcome(ofRead: response, path: path, expecting: .xml) == .absent else {
                    throw CWAError.unsupportedServer("unexpected redirect to \(response.header("location") ?? "?")")
                }
                return []
            }
        } else {
            response = try await sendBasic(HTTPRequest(path: path, auth: .basic, expects: .xml))
        }
        if kind == .magic, ResponseClassifier.looksLikeLoginPage(response) {
            throw CWAError.unauthorized(.invalidCredentials)
        }
        let feed = try OPDSParser().parse(response.body)
        // Every entry of a shelf index is a shelf. One that cannot be read must not be dropped:
        // the sync replaces the local shelves with this list.
        let shelves = feed.entries.compactMap { RemoteShelf(entry: $0, kind: kind) }
        guard shelves.count == feed.entries.count else {
            throw CWAError.unsupportedServer("\(path) has \(feed.entries.count - shelves.count) entries that are not shelves")
        }
        return shelves
    }

    private func opdsBookPage(path: String, offset: Int) async throws -> OPDSBookPage {
        let query = offset > 0 ? [URLQueryItem(name: "offset", value: String(offset))] : []
        let response = try await sendBasic(HTTPRequest(path: path, query: query, auth: .basic, expects: .xml))
        let feed = try OPDSParser().parse(response.body)
        return OPDSBookPage(
            books: feed.entries.compactMap(OPDSBookEntry.init(entry:)),
            entryCount: feed.entries.count,
            hasNextLink: feed.nextHref != nil
        )
    }
}

// MARK: - Profiles without a password (Phase 7, B3)

extension CWAClient {
    /// Whether the OPDS feeds (HTTP Basic) can be used. A browser sign-in has no password for
    /// them, an address with a proxy's own `Authorization` header cannot carry it, and a server
    /// may not offer them (`capabilities.opdsFeeds`); the sync then skips the
    /// formats pass and reads shelves from the HTML pages.
    public var supportsFeeds: Bool { session.basicRoutesUsable && capabilities.opdsFeeds != false }

    /// Whether `/ajax/book/<uuid>` (HTTP Basic) can be used for book details; otherwise the
    /// details pass reads `/book/<id>` pages.
    public var supportsDetailsRoute: Bool { !usesJSONAPI && session.basicRoutesUsable && capabilities.bookDetailsRoute != false }

    /// Sends an HTTP Basic route. NextGen accepts a gateway's sign-in header on these routes only
    /// when its administrator says so ("Accept the header for OPDS and KOReader too"); a header
    /// sign-in refused here is still signed in everywhere else, so the client stops using the
    /// Basic routes and callers read the HTML pages instead.
    func sendBasic(_ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            return try await session.send(request)
        } catch let error as CWAError {
            if case .unauthorized = error, session.basicPolicy == .headers {
                var known = capabilities
                known.opdsFeeds = false
                known.bookDetailsRoute = false
                capabilities = known
            }
            throw error
        }
    }

    /// The account name on `/me` (session auth): the check for a header-only or browser sign-in.
    /// Throws `unauthorized` when the request is not signed in.
    public func accountName() async throws -> String {
        if usesJSONAPI { return try await apiAccountName() }
        do {
            let response = try await session.send(HTTPRequest(path: "/me", expects: .html))
            let page = try HTMLPageParser().parse(response.bodyText)
            guard page.layoutRoles.isLayoutPage, let name = page.accountName else {
                throw CWAError.unsupportedServer("/me did not show an account")
            }
            return name
        } catch let error where error as? CWAError != .unauthorized(.sessionExpired) {
            // A browser sign-in's check can be the first call to a server: CWA 5 has no such page.
            guard session.capabilityBox.version == nil, try await serverVersion().usesJSONAPI else { throw error }
            return try await apiAccountName()
        }
    }

    private func apiAccountName() async throws -> String {
        guard let name = try await apiAccount().string("name") else { throw CWAError.unsupportedServer("no account name") }
        return name
    }

    /// The signed-in account's locale (`<html lang>` on `/me`, e.g. "de", "pt_BR"): the language
    /// CWA uses for language names in listings and expects in language writes.
    public func accountLocale() async throws -> String {
        if usesJSONAPI {
            guard let locale = try await apiAccount().string("locale") else { throw CWAError.unsupportedServer("no account language") }
            return locale
        }
        let response = try await session.send(HTTPRequest(path: "/me", expects: .html))
        let page = try HTMLPageParser().parse(response.bodyText)
        guard page.layoutRoles.isLayoutPage, let locale = page.pageLanguage else {
            throw CWAError.unsupportedServer("/me did not name the account's language")
        }
        return locale
    }

    /// Up to five language names in the account's locale that contain `query`
    /// (`/get_languages_json?q=`, case-insensitive; names starting with it come first). These are
    /// the only names a languages write accepts (API_NOTES §15).
    public func languageNames(matching query: String) async throws -> [String] {
        if usesJSONAPI { return try await apiLanguages(matching: query).map(\.name) }
        let response = try await session.send(HTTPRequest(
            path: "/get_languages_json", query: [URLQueryItem(name: "q", value: query)], expects: .json))
        guard let rows = try? JSONSerialization.jsonObject(with: response.body) as? [[String: Any]] else {
            throw CWAError.unsupportedServer("/get_languages_json did not answer with a list")
        }
        return rows.compactMap { $0["name"] as? String }
    }

    /// Shelves from the layout's sidebar (session auth). `/me` is the lightest layout page.
    public func htmlShelves() async throws -> [RemoteShelf] {
        if usesJSONAPI { return try await apiShelves() }
        let response = try await session.send(HTTPRequest(path: "/me", expects: .html))
        return try ShelfPageParser.sidebarShelves(response.bodyText)
    }

    /// The books on a regular shelf, from its page (session auth). Entries carry only the book id.
    /// One book's formats, sizes, rating and tags from its HTML page (session auth), for a profile
    /// without HTTP Basic. `nil` when the server does not know the book.
    public func pageDetails(bookID: Int) async throws -> RemoteBookDetails? {
        if usesJSONAPI { return try await apiDetails(bookID) }
        do {
            let response = try await session.send(HTTPRequest(path: "/book/\(bookID)", expects: .html))
            return try BookPageParser.details(response.bodyText, bookID: bookID)
        } catch CWAError.server(let status, _) where status == 404 {
            return nil
        }
    }

    public func htmlShelfBooks(_ shelf: RemoteShelf) async throws -> [OPDSBookEntry] {
        if usesJSONAPI { return try await apiShelfBooks(shelf) }
        let path = shelf.kind == .regular ? "/shelf/\(shelf.id)" : "/magicshelf/\(shelf.id)"
        let response = try await session.send(HTTPRequest(path: path, expects: .html))
        // CWA answers a shelf this session may not open with a redirect to the index, not an
        // error: a session that ended on a server with anonymous browsing (the index then shows
        // the Guest's library), or a shelf made private meanwhile. Its page has no books, and the
        // sync replaces the shelf's local membership with this list.
        if response.isRedirect {
            throw CWAError.unsupportedServer("\(path) redirected to \(response.header("location") ?? "?"): the shelf is not open to this session")
        }
        return try ShelfPageParser.bookIDs(response.bodyText).map(OPDSBookEntry.init(bookID:))
    }
}
