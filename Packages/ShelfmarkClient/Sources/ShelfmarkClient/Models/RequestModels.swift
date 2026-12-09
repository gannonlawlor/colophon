import Foundation

/// `GET /api/request-policy`, already resolved for the current user by the server.
public struct RequestPolicy: Sendable, Equatable, JSONDecodable {
    public struct SourceModes: Sendable, Equatable, Hashable {
        public var source: String
        public var supportedContentTypes: [ContentType]
        public var browseResultsAreReleases: Bool
        public var modes: [ContentType: PolicyMode]

        public init(source: String, modes: [ContentType: PolicyMode], supportedContentTypes: [ContentType] = [.ebook], browseResultsAreReleases: Bool = false) {
            self.source = source
            self.modes = modes
            self.supportedContentTypes = supportedContentTypes
            self.browseResultsAreReleases = browseResultsAreReleases
        }
    }

    public var requestsEnabled: Bool
    public var isAdmin: Bool
    public var allowNotes: Bool
    public var defaults: [ContentType: PolicyMode]
    public var sourceModes: [SourceModes]

    public init(requestsEnabled: Bool, isAdmin: Bool, allowNotes: Bool = true,
                defaults: [ContentType: PolicyMode], sourceModes: [SourceModes] = []) {
        self.requestsEnabled = requestsEnabled
        self.isAdmin = isAdmin
        self.allowNotes = allowNotes
        self.defaults = defaults
        self.sourceModes = sourceModes
    }

    init(json: JSONObject) {
        requestsEnabled = json.bool("requests_enabled") ?? false
        isAdmin = json.bool("is_admin") ?? false
        allowNotes = json.bool("allow_notes") ?? false
        var defaults: [ContentType: PolicyMode] = [:]
        for (key, value) in json.object("defaults").fields {
            if let mode = value.string { defaults[ContentType(rawValue: key)] = PolicyMode(rawValue: mode) }
        }
        self.defaults = defaults
        sourceModes = json.array("source_modes").compactMap { value in
            let item = JSONObject(value)
            guard let source = item.text("source") else { return nil }
            var modes: [ContentType: PolicyMode] = [:]
            for (key, value) in item.object("modes").fields {
                if let mode = value.string { modes[ContentType(rawValue: key)] = PolicyMode(rawValue: mode) }
            }
            return SourceModes(
                source: source, modes: modes,
                supportedContentTypes: item.strings("supported_content_types").map(ContentType.init(rawValue:)),
                browseResultsAreReleases: item.bool("browse_results_are_releases") ?? false)
        }
    }
}

/// A book request (`/api/requests`, `/api/admin/requests`).
public struct RequestRecord: Sendable, Equatable, Hashable, Identifiable, JSONDecodable {
    public var id: Int
    public var userID: Int?
    public var username: String?
    public var status: RequestStatus
    /// The linked download's state (`none` until an approval queues something).
    public var deliveryState: String
    public var lastFailureReason: String?
    public var level: RequestLevel
    public var policyMode: PolicyMode?
    public var contentType: ContentType
    public var sourceHint: String?
    public var title: String
    public var author: String?
    public var year: String?
    public var preview: String?
    public var bookProvider: String?
    public var bookProviderID: String?
    /// The release a release-level request asks for (verbatim, for fulfilling).
    public var release: Release?
    public var note: String?
    public var adminNote: String?
    public var reviewerUsername: String?
    public var createdAt: Date?
    public var updatedAt: Date?

    public init(id: Int, title: String, status: RequestStatus, level: RequestLevel = .book, author: String? = nil,
                username: String? = nil, deliveryState: String = "none", release: Release? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.level = level
        self.author = author
        self.username = username
        self.deliveryState = deliveryState
        self.release = release
        self.contentType = .ebook
    }

    init(json: JSONObject) {
        id = json.int("id") ?? 0
        userID = json.int("user_id")
        username = json.text("username")
        status = RequestStatus(rawValue: json.text("status") ?? "pending")
        deliveryState = json.text("delivery_state") ?? "none"
        lastFailureReason = json.text("last_failure_reason")
        level = RequestLevel(rawValue: json.text("request_level") ?? "book")
        policyMode = json.text("policy_mode").map(PolicyMode.init(rawValue:))
        contentType = ContentType(rawValue: json.text("content_type") ?? "ebook")
        sourceHint = json.text("source_hint")
        let book = json.object("book_data")
        title = book.text("title") ?? "Untitled"
        author = book.text("author")
        year = book.string("year")
        preview = book.text("preview")
        bookProvider = book.text("provider")
        bookProviderID = book.text("provider_id")
        let releaseJSON = json.object("release_data")
        release = releaseJSON.has("source_id") ? Release(json: releaseJSON) : nil
        note = json.text("note")
        adminNote = json.text("admin_note")
        reviewerUsername = json.text("reviewer_username")
        createdAt = json.text("created_at").flatMap(ShelfmarkDates.parse)
        updatedAt = json.text("updated_at").flatMap(ShelfmarkDates.parse)
    }

    /// The download state of an approved request, when it has one.
    public var delivery: DownloadState? {
        deliveryState == "none" ? nil : DownloadState(rawValue: deliveryState)
    }
}

/// `GET /api/admin/requests/count`.
public struct RequestCounts: Sendable, Equatable, JSONDecodable {
    public var pending: Int
    public var total: Int

    init(json: JSONObject) {
        pending = json.int("pending") ?? 0
        total = json.int("total") ?? 0
    }
}

/// What `POST /api/requests` did.
public enum RequestOutcome: Sendable, Equatable {
    /// A request was created and waits for an admin.
    case requested(RequestRecord)
    /// The policy allows downloading, so the server queued the release straight away.
    case queued(QueueResult)
}

/// What an admin approval sends.
public enum Fulfilment: Sendable, Equatable {
    /// Queue the release the request names (release-level requests).
    case asRequested
    /// Queue this release instead (book-level requests).
    case release(Release)
    /// Mark it fulfilled without downloading anything.
    case manual
}

enum ShelfmarkDates {
    /// Request records use naive UTC "YYYY-MM-DD HH:MM:SS"; other routes use ISO 8601.
    static func parse(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let date = formatter.date(from: text) { return date }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: text)
    }
}
