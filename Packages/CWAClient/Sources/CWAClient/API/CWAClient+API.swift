import Foundation

/// CWA 5 and later: the JSON API (`/api/v1`, docs/API_NOTES.md §18).
///
/// CWA 5 dropped the web pages, `/ajax/…` and the forms every other product of the family has.
/// The client keeps one public method per thing the app does; each of them asks `usesJSONAPI` and
/// calls its `api…` counterpart in this folder. What did not change is shared: `/health`, covers,
/// downloads, the OPDS feeds and the Kobo routes.
///
/// Which library: lists show the library the account chose as its own on the server, as its OPDS
/// feeds and its Kobo do. The client sends no `X-CWA-Library` header, so all three agree.
extension CWAClient {
    /// Whether this server is spoken to through `/api/v1`, by the version last read from it.
    public var usesJSONAPI: Bool { session.capabilityBox.usesJSONAPI }

    static let apiPageSize = 200 // the server's maximum

    /// A request with an optional JSON body.
    static func apiRequest(_ method: HTTPRequest.Method = .get, _ path: String, query: [(String, String)] = [],
                           json: [String: Any]? = nil, timeout: TimeInterval? = nil, replays: Bool? = nil) throws -> HTTPRequest {
        HTTPRequest(method: method, path: "/api/v1" + path, query: query.map { URLQueryItem(name: $0.0, value: $0.1) },
                    body: try json.map { .json(try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys])) } ?? .none,
                    expects: .json, timeout: timeout, replaysAfterRelogin: replays)
    }

    /// Sends a request and reads the object it answers with (an empty answer is an empty object).
    func api(_ request: HTTPRequest) async throws -> JSONObject {
        let response = try await session.send(request)
        return response.body.isEmpty ? JSONObject([:]) : try JSONObject.decode(response.body, context: request.path)
    }

    /// A change of a book's metadata: one at a time (`APIWriteGate`).
    func apiPatch(_ path: String, _ body: [String: Any]) async throws -> JSONObject {
        let request = try Self.apiRequest(.patch, path, json: body)
        await session.apiWrites.enter()
        do {
            let answer = try await api(request)
            await session.apiWrites.leave()
            return answer
        } catch {
            await session.apiWrites.leave()
            throw error
        }
    }

    func apiGet(_ path: String, query: [(String, String)] = []) async throws -> JSONObject {
        try await api(try Self.apiRequest(.get, path, query: query))
    }

    /// The `items` of a list answer. A list without them is not taken for an empty one.
    static func apiItems(_ object: JSONObject, _ path: String) throws -> [JSONObject] {
        guard let items = object.objects("items") else { throw CWAError.unsupportedServer("\(path) has no items") }
        return items
    }

    /// Every item of a paged list.
    func apiAllItems(_ path: String, query: [(String, String)] = []) async throws -> [JSONObject] {
        var all: [JSONObject] = []
        var page = 1
        while true {
            let answer = try await apiGet(path, query: query + [("page", String(page)), ("per_page", String(Self.apiPageSize))])
            let items = try Self.apiItems(answer, path)
            all += items
            guard let total = answer.int("total") else { throw CWAError.unsupportedServer("\(path) has no total") }
            if all.count >= total || items.isEmpty { return all }
            page += 1
        }
    }

    // MARK: - Account

    /// The signed-in account; renews an ended session, and never returns the guest.
    func apiAccount() async throws -> JSONObject {
        try JSONObject.decode(try await session.apiAccount(), context: "auth/me")
    }

    static func apiPermissions(_ account: JSONObject) -> AccountPermissions {
        let role = account.object("role")
        let isAdmin = role?.bool("admin") ?? false
        return AccountPermissions(
            isAdmin: isAdmin, canUpload: role?.bool("upload") ?? false, canEdit: isAdmin || role?.bool("edit") ?? false,
            canDelete: role?.bool("delete_books") ?? false, canDownload: role?.bool("download") ?? false
        )
    }

    /// The account's profile settings (`profile`) and choices (`options`).
    func apiProfile() async throws -> (profile: JSONObject, options: JSONObject) {
        let answer = try await apiGet("/auth/me/profile")
        guard let profile = answer.object("profile") else { throw CWAError.unsupportedServer("the account has no profile") }
        return (profile, answer.object("options") ?? JSONObject([:]))
    }

    static func apiAddresses(_ profile: JSONObject) -> [String] {
        (profile.string("kindle_mail") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func apiServerInfo(version: ServerVersion) async throws -> ServerInfo {
        let account = try await apiAccount()
        let profile = try await apiProfile().profile
        return ServerInfo(version: version, permissions: Self.apiPermissions(account), eReaderAddresses: Self.apiAddresses(profile))
    }

    /// The sign-in page as a signed-out visitor gets it (`GET /auth/config`). `nil` when the
    /// server has no such route.
    func apiLoginPageInfo() async throws -> LoginPageInfo? {
        let response: HTTPResponse
        do {
            response = try await session.send(HTTPRequest(path: "/api/v1/auth/config", auth: .anonymous, expects: .json))
        } catch CWAError.server(status: 404, message: _) {
            return nil
        } catch CWAError.unsupportedServer {
            return nil
        }
        guard let config = try? JSONObject.decode(response.body, context: "auth/config"),
              let standard = config.bool("standard_login") else { return nil }
        let providers = config.objects("oauth_providers") ?? []
        func kind(_ provider: JSONObject) -> LoginPageInfo.OAuthProvider {
            LoginPageInfo.OAuthProvider(rawValue: (provider.string("name") ?? provider.string("id") ?? "").lowercased()) ?? .generic
        }
        return LoginPageInfo(
            hasPasswordForm: standard, standardLoginDisabled: !standard,
            offersPasswordReset: config.bool("password_reset") ?? false,
            oauthProviders: providers.map(kind),
            genericLoginLabel: providers.first { kind($0) == .generic }?.string("label"),
            offersMagicLink: config.bool("remote_login") ?? false
        )
    }

    // MARK: - Capabilities

    func apiCapabilities(version: ServerVersion, permissions: AccountPermissions, now: Date) async throws -> ServerCapabilities {
        var result = ServerCapabilities(serverVersion: version.raw, probedAt: now)
        result.singleFieldEdits = true
        result.toggleRoutes = false // read and archived are set to a value
        result.bookDetailsRoute = false // details are read by id, with the session
        result.magicShelves = true
        result.formatUploads = false
        result.uploads = permissions.canUpload
        if permissions.isAdmin { result.cwaAdminRoutes = true }
        if session.basicRoutesUsable {
            switch try await probeRead(HTTPRequest(path: "/opds", auth: .basic, expects: .xml)) {
            case .present: result.opdsFeeds = true
            case .absent: result.opdsFeeds = false
            case .unknown: result.isComplete = false
            }
        }
        do {
            result.koboSync = try await apiAccount().object("features")?.bool("kobo_sync")
            // Metadata search is for editors; the route refuses others.
            result.metadataProviders = permissions.canEdit ? try await metadataProviders().contains(where: \.isSearchable) : false
        } catch is CWAError {
            result.isComplete = false
        }
        return result
    }

    // MARK: - Languages

    /// Language names in the account's locale by code, for the languages in the library.
    func apiLanguageNames() async throws -> [String: String] {
        let languages = try await apiProfile().options.objects("languages") ?? []
        return Dictionary(languages.compactMap { item in
            item.string("code").flatMap { code in item.string("name").map { (code, $0) } }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Languages matching `text` (at most five, in the account's locale).
    func apiLanguages(matching text: String) async throws -> [(code: String, name: String)] {
        let answer = try await apiGet("/search/suggest", query: [("kind", "languages"), ("q", text)])
        return try Self.apiItems(answer, "/search/suggest").compactMap { item in
            item.string("id").flatMap { code in item.string("name").map { (code, $0) } }
        }
    }

    /// The codes of language names, as the API takes them. A name the server does not know is
    /// refused here: nothing is sent.
    func apiLanguageCodes(_ names: [String]) async throws -> [String] {
        guard !names.isEmpty else { return [] }
        let known = try await apiLanguageNames()
        var codes: [String] = []
        for name in names {
            func matches(_ other: String) -> Bool { other.compare(name, options: [.caseInsensitive]) == .orderedSame }
            if let code = known.first(where: { matches($0.value) })?.key {
                codes.append(code)
            } else if let code = try await apiLanguages(matching: name).first(where: { matches($0.name) || matches($0.code) })?.code {
                codes.append(code)
            } else {
                throw CWAError.rejected("“\(name)” is not a language the server knows.")
            }
        }
        return codes
    }
}
