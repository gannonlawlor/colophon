import Foundation

/// `GET /api/health`.
public struct HealthStatus: Sendable, Equatable, JSONDecodable {
    public var status: String?
    public var coordinator: String?
    public var isOK: Bool { status == "ok" }

    init(json: JSONObject) {
        status = json.text("status")
        coordinator = json.text("coordinator")
    }
}

/// `GET /api/auth/check`. Ignores the API key (reports `authenticated: false` with only a key).
public struct AuthCheck: Sendable, Equatable, JSONDecodable {
    public var authenticated: Bool
    public var authRequired: Bool
    public var authMode: AuthMode
    public var isAdmin: Bool
    public var username: String?
    public var displayName: String?
    public var logoutURL: String?

    public init(authenticated: Bool, authRequired: Bool, authMode: AuthMode, isAdmin: Bool, username: String?, displayName: String?) {
        self.authenticated = authenticated
        self.authRequired = authRequired
        self.authMode = authMode
        self.isAdmin = isAdmin
        self.username = username
        self.displayName = displayName
    }

    init(json: JSONObject) {
        authenticated = json.bool("authenticated") ?? false
        authRequired = json.bool("auth_required") ?? true
        authMode = AuthMode(rawValue: json.text("auth_mode") ?? "unavailable")
        isAdmin = json.bool("is_admin") ?? false
        username = json.text("username")
        displayName = json.text("display_name")
        logoutURL = json.text("logout_url")
    }
}

/// The signed-in user from `GET /api/users/me/edit-context` (works with the API key too).
public struct ShelfmarkUser: Sendable, Equatable, JSONDecodable {
    public var id: Int?
    public var username: String
    public var displayName: String?
    public var role: String
    public var authSource: String?
    public var isAdmin: Bool { role.lowercased() == "admin" }

    public init(id: Int?, username: String, displayName: String?, role: String, authSource: String? = nil) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.role = role
        self.authSource = authSource
    }

    init(json: JSONObject) {
        let user = json.has("user") ? json.object("user") : json
        id = user.int("id")
        username = user.text("username") ?? ""
        displayName = user.text("display_name")
        role = user.text("role") ?? "user"
        authSource = user.text("auth_source")
    }
}

/// `GET /api/config` (the parts Colophon uses).
public struct ServerConfig: Sendable, Equatable, JSONDecodable {
    public struct Language: Sendable, Equatable, Hashable {
        public var code: String
        public var name: String
    }

    /// e.g. `v1.8.0`.
    public var releaseVersion: String?
    public var buildVersion: String?
    /// `universal` (metadata first) or `direct` (legacy; not supported by Colophon).
    public var searchMode: String?
    public var defaultContentType: ContentType
    public var supportedFormats: [String]
    public var supportedAudiobookFormats: [String]
    public var bookLanguages: [Language]
    /// The server's default language code(s), e.g. `["en"]`.
    public var defaultLanguages: [String]
    public var releaseSearchTimeout: TimeInterval?
    public var calibreWebURL: String?
    public var booksOutputMode: String?

    public var isUniversalSearch: Bool { (searchMode ?? "universal") == "universal" }

    init(json: JSONObject) {
        releaseVersion = json.text("release_version")
        buildVersion = json.text("build_version")
        searchMode = json.text("search_mode")
        defaultContentType = ContentType(rawValue: json.text("default_content_type") ?? "ebook")
        supportedFormats = json.strings("supported_formats").map { $0.lowercased() }
        supportedAudiobookFormats = json.strings("supported_audiobook_formats").map { $0.lowercased() }
        bookLanguages = json.array("book_languages").compactMap { value in
            let item = JSONObject(value)
            guard let code = item.text("code") else { return nil }
            return Language(code: code, name: item.text("language") ?? code)
        }
        if let single = json.text("default_language") {
            defaultLanguages = single.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        } else {
            defaultLanguages = json.strings("default_language")
        }
        releaseSearchTimeout = json.double("release_search_timeout")
        calibreWebURL = json.text("calibre_web_url")
        booksOutputMode = json.text("books_output_mode")
    }
}

/// One metadata provider from `GET /api/metadata/providers`.
public struct MetadataProvider: Sendable, Equatable, Hashable {
    public var name: String
    public var displayName: String
    public var requiresAuth: Bool
    public var enabled: Bool
    public var available: Bool
}

/// `GET /api/metadata/providers`.
public struct MetadataProviders: Sendable, Equatable, JSONDecodable {
    public var providers: [MetadataProvider]
    public var configuredProvider: String?

    init(json: JSONObject) {
        providers = json.array("providers").compactMap { value in
            let item = JSONObject(value)
            guard let name = item.text("name") else { return nil }
            return MetadataProvider(
                name: name, displayName: item.text("display_name") ?? name,
                requiresAuth: item.bool("requires_auth") ?? false,
                enabled: item.bool("enabled") ?? false, available: item.bool("available") ?? false)
        }
        configuredProvider = json.text("configured_provider")
    }
}

/// `GET /api/metadata/config`: search fields, sorts and capabilities of the provider in use.
public struct MetadataProviderConfig: Sendable, Equatable, JSONDecodable {
    public struct Capability: Sendable, Equatable, Hashable {
        public var key: String
        public var fieldKey: String?
        public var sort: String?
    }

    public struct SearchField: Sendable, Equatable, Hashable {
        public var key: String
        public var label: String
        public var type: String?
    }

    public struct SortOption: Sendable, Equatable, Hashable {
        public var value: String
        public var label: String
    }

    public var provider: String?
    public var displayName: String?
    public var enabled: Bool
    public var available: Bool
    public var searchFields: [SearchField]
    public var capabilities: [Capability]
    public var sortOptions: [SortOption]
    public var defaultSort: String?

    /// Series browsing (Hardcover in v1.8.0): search by series name, sort by series order.
    public var seriesCapability: Capability? { capabilities.first { $0.key == "view_series" } }

    public init(provider: String?, capabilities: [Capability] = [], searchFields: [SearchField] = [], sortOptions: [SortOption] = []) {
        self.provider = provider
        self.enabled = true
        self.available = true
        self.capabilities = capabilities
        self.searchFields = searchFields
        self.sortOptions = sortOptions
    }

    init(json: JSONObject) {
        provider = json.text("provider")
        displayName = json.text("display_name")
        enabled = json.bool("enabled") ?? true
        available = json.bool("available") ?? true
        searchFields = json.array("search_fields").compactMap { value in
            let item = JSONObject(value)
            guard let key = item.text("key") else { return nil }
            return SearchField(key: key, label: item.text("label") ?? key, type: item.text("type"))
        }
        capabilities = json.array("capabilities").compactMap { value in
            let item = JSONObject(value)
            guard let key = item.text("key") else { return nil }
            return Capability(key: key, fieldKey: item.text("field_key"), sort: item.text("sort"))
        }
        sortOptions = json.array("sort_options").compactMap { value in
            let item = JSONObject(value)
            guard let raw = item.text("value") else { return nil }
            return SortOption(value: raw, label: item.text("label") ?? raw)
        }
        defaultSort = json.text("default_sort")
    }
}

/// One release source from `GET /api/release-sources`.
public struct ReleaseSource: Sendable, Equatable, Hashable, JSONDecodable {
    public var name: String
    public var displayName: String
    public var enabled: Bool
    public var supportedContentTypes: [ContentType]
    public var browseResultsAreReleases: Bool

    public init(name: String, displayName: String? = nil, enabled: Bool, supportedContentTypes: [ContentType] = [.ebook], browseResultsAreReleases: Bool = false) {
        self.name = name
        self.displayName = displayName ?? name
        self.enabled = enabled
        self.supportedContentTypes = supportedContentTypes
        self.browseResultsAreReleases = browseResultsAreReleases
    }

    init(json: JSONObject) {
        name = json.text("name") ?? ""
        displayName = json.text("display_name") ?? name
        enabled = json.bool("enabled") ?? false
        supportedContentTypes = json.strings("supported_content_types").map(ContentType.init(rawValue:))
        browseResultsAreReleases = json.bool("browse_results_are_releases") ?? false
    }
}
