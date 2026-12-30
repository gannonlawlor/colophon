import Foundation

/// A Kobo reading status as CWA's Kobo API reports it (API_NOTES §8.3).
public enum KoboReadStatus: String, Sendable, Equatable, Codable {
    case readyToRead = "ReadyToRead"
    case reading = "Reading"
    case finished = "Finished"
}

/// Where a Kobo (or Colophon) reader is inside a book. For a KEPUB, `type` is `"KoboSpan"`,
/// `value` the span id (`"kobo.12.3"`) and `source` the chapter file's path inside the EPUB
/// (`"OEBPS/ch04.xhtml"`).
public struct KoboLocation: Sendable, Equatable, Codable {
    public var value: String
    public var type: String
    public var source: String

    public init(value: String, type: String = KoboLocation.koboSpanType, source: String) {
        self.value = value
        self.type = type
        self.source = source
    }

    public static let koboSpanType = "KoboSpan"

    /// Whether this names a `koboSpan` element (the exact position a Kobo records).
    public var isKoboSpan: Bool { type == Self.koboSpanType && value.hasPrefix("kobo.") }

    enum CodingKeys: String, CodingKey {
        case value = "Value", type = "Type", source = "Source"
    }
}

/// `CurrentBookmark`: overall and chapter progress (0–100) and the exact location.
public struct KoboBookmark: Sendable, Equatable {
    /// Progress through the whole book, 0–100.
    public var progressPercent: Double?
    /// Progress through the current chapter file, 0–100.
    public var contentSourceProgressPercent: Double?
    public var location: KoboLocation?
    public var lastModified: Date?

    public init(progressPercent: Double? = nil, contentSourceProgressPercent: Double? = nil,
                location: KoboLocation? = nil, lastModified: Date? = nil) {
        self.progressPercent = progressPercent
        self.contentSourceProgressPercent = contentSourceProgressPercent
        self.location = location
        self.lastModified = lastModified
    }
}

/// One book's reading state on the server (`GET /kobo/<token>/v1/library/<uuid>/state`).
public struct KoboReadingState: Sendable, Equatable {
    /// The book's uuid.
    public var entitlementID: String
    public var lastModified: Date?
    /// When the position last changed (equal to `lastModified` on CWA 4.0.8).
    public var priorityTimestamp: Date?
    public var status: KoboReadStatus
    public var timesStartedReading: Int
    public var bookmark: KoboBookmark

    public init(entitlementID: String, lastModified: Date? = nil, priorityTimestamp: Date? = nil,
                status: KoboReadStatus = .readyToRead, timesStartedReading: Int = 0, bookmark: KoboBookmark = KoboBookmark()) {
        self.entitlementID = entitlementID
        self.lastModified = lastModified
        self.priorityTimestamp = priorityTimestamp
        self.status = status
        self.timesStartedReading = timesStartedReading
        self.bookmark = bookmark
    }

    /// Whether the server holds a reading position. A first `GET` creates an empty state (no
    /// location, no progress), which must not count as "the Kobo is at the start".
    public var hasPosition: Bool {
        bookmark.location != nil || bookmark.progressPercent != nil
    }
}

/// A position to store on the server (`PUT /kobo/<token>/v1/library/<uuid>/state`).
public struct KoboStateUpdate: Sendable, Equatable {
    public var bookUUID: String
    /// 0–100.
    public var progressPercent: Double
    /// 0–100.
    public var contentSourceProgressPercent: Double
    public var location: KoboLocation?
    public var status: KoboReadStatus

    public init(bookUUID: String, progressPercent: Double, contentSourceProgressPercent: Double,
                location: KoboLocation?, status: KoboReadStatus) {
        self.bookUUID = bookUUID
        self.progressPercent = progressPercent
        self.contentSourceProgressPercent = contentSourceProgressPercent
        self.location = location
        self.status = status
    }

    /// The JSON CWA expects: all of `CurrentBookmark`, `Statistics` and `StatusInfo` must be
    /// present, and the bookmark must carry both percentages (a missing key is a 400). CWA
    /// ignores `LastModified` and stamps its own time; NextGen drops the status without it.
    public func jsonBody(lastModified: Date = Date()) throws -> Data {
        var bookmark: [String: Any] = [
            "ProgressPercent": Self.clamp(progressPercent),
            "ContentSourceProgressPercent": Self.clamp(contentSourceProgressPercent),
        ]
        if let location {
            bookmark["Location"] = ["Value": location.value, "Type": location.type, "Source": location.source]
        }
        let state: [String: Any] = [
            "EntitlementId": bookUUID,
            "LastModified": lastModified.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
            "CurrentBookmark": bookmark,
            "Statistics": [String: Any](),
            "StatusInfo": ["Status": status.rawValue],
        ]
        return try JSONSerialization.data(withJSONObject: ["ReadingStates": [state]], options: [.sortedKeys])
    }

    /// Kobo stores whole-ish percentages; keep two decimals and stay inside 0–100.
    static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return (min(100, max(0, value)) * 100).rounded() / 100
    }
}

/// Parses the Kobo reading-state API's JSON.
public enum KoboStateParser {
    /// The state array a `GET` returns; `nil` when it holds nothing for `uuid`.
    public static func parse(_ data: Data, uuid: String) throws -> KoboReadingState? {
        guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CWAError.decoding("Kobo reading state is not a list")
        }
        guard let object = array.first(where: { ($0["EntitlementId"] as? String)?.caseInsensitiveCompare(uuid) == .orderedSame })
        else { return nil }
        let statusInfo = object["StatusInfo"] as? [String: Any] ?? [:]
        let bookmarkObject = object["CurrentBookmark"] as? [String: Any] ?? [:]
        var location: KoboLocation?
        if let loc = bookmarkObject["Location"] as? [String: Any],
           let value = loc["Value"] as? String, !value.isEmpty {
            location = KoboLocation(value: value, type: loc["Type"] as? String ?? "", source: loc["Source"] as? String ?? "")
        }
        let bookmark = KoboBookmark(
            progressPercent: number(bookmarkObject["ProgressPercent"]),
            contentSourceProgressPercent: number(bookmarkObject["ContentSourceProgressPercent"]),
            location: location,
            lastModified: date(bookmarkObject["LastModified"])
        )
        return KoboReadingState(
            entitlementID: object["EntitlementId"] as? String ?? uuid,
            lastModified: date(object["LastModified"]),
            priorityTimestamp: date(object["PriorityTimestamp"]),
            status: (statusInfo["Status"] as? String).flatMap(KoboReadStatus.init(rawValue:)) ?? .readyToRead,
            timesStartedReading: (statusInfo["TimesStartedReading"] as? NSNumber)?.intValue ?? 0,
            bookmark: bookmark
        )
    }

    /// Whether a `PUT` answer reports success.
    public static func updateSucceeded(_ data: Data) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return (object["RequestResult"] as? String) == "Success"
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    /// Kobo timestamps: `2026-12-10T21:00:04Z` (also accepts fractional seconds).
    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// The Kobo sync token: the `<token>` in a Kobo's `api_endpoint=https://host/kobo/<token>`.
public enum KoboToken {
    /// Whether opening the "Create/View" token page leaves the library alone. CWA up to 4.0.6
    /// (and every 3.x) converts every book that has an EPUB and no KEPUB to KEPUB whenever the
    /// page is rendered (upstream `cps/kobo_auth.py`; removed in 4.0.7). Seen on 4.0.6 in the
    /// version matrix: a second file on books, and a server busy for minutes.
    public static func tokenPageIsReadOnly(on version: ServerVersion) -> Bool {
        switch version.product {
        // Calibre-Web does the same conversion when kepubify is installed; its version does not matter.
        case .calibreWeb: false
        case .cwa: version >= ServerVersion(raw: "4.0.7", major: 4, minor: 0, patch: 7)
        // Read in 4.1.121's source; earlier NextGen releases were not looked at.
        case .nextGen: version >= ServerVersion(raw: "4.1.121", product: .nextGen, major: 4, minor: 1, patch: 121)
        }
    }

    /// A token on its own, or the token inside a pasted `api_endpoint` line or URL. `nil` when
    /// the text holds none. CWA's tokens are 32 hex characters.
    public static func parse(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = trimmed.firstMatch(of: /\/kobo\/([0-9A-Za-z]{16,64})(?:[\/\s]|$)/) {
            return String(match.1)
        }
        if trimmed.wholeMatch(of: /[0-9A-Za-z]{16,64}/) != nil { return trimmed }
        return nil
    }

    /// The token on CWA's "Create/View" page (`/kobo_auth/generate_auth_token/<id>`): the
    /// `api_endpoint` URL, or on a localhost address the "Kobo Token:" line.
    public static func fromTokenPage(_ html: String) -> String? {
        if let match = html.firstMatch(of: /api_endpoint=\S*\/kobo\/([0-9A-Za-z]{16,64})/) {
            return String(match.1)
        }
        if let match = html.firstMatch(of: /Kobo Token:\s*([0-9A-Za-z]{16,64})/) {
            return String(match.1)
        }
        return nil
    }

    /// The "Create/View" link on `/me` (present only while the server's Kobo sync is on).
    public static func tokenPagePath(inProfilePage html: String) -> String? {
        html.firstMatch(of: /\/kobo_auth\/generate_auth_token\/\d+/).map { String($0.output) }
    }
}
