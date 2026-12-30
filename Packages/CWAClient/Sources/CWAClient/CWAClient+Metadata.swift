import Foundation
import os

/// Console: subsystem `com.jackabee.colophon`, category `MetadataFetch` (shared with the app's search).
private let metadataLogger = Logger(subsystem: "com.jackabee.colophon", category: "MetadataFetch")

/// A metadata source the server can search (`GET /metadata/provider`, API_NOTES §6).
public struct MetadataProvider: Sendable, Equatable, Hashable, Identifiable {
    /// Route id (`google`, `ibdb`, …).
    public var id: String
    /// Display name.
    public var name: String
    /// The account's own switch (stored in the user's view settings on the server).
    public var isActive: Bool
    /// The admin's switch in the CWA settings; a provider that is off here is never searched.
    public var isGloballyEnabled: Bool

    public init(id: String, name: String, isActive: Bool, isGloballyEnabled: Bool) {
        self.id = id
        self.name = name
        self.isActive = isActive
        self.isGloballyEnabled = isGloballyEnabled
    }

    /// Searched by `/metadata/search` (both switches on).
    public var isSearchable: Bool { isActive && isGloballyEnabled }
}

/// One result from a metadata provider, as the server returns it, lightly typed. Values are not
/// normalised here (see `ProviderMetadataNormaliser` in LibrarySync).
public struct ProviderRecord: Sendable, Equatable, Hashable, Identifiable {
    /// Unique within one search: provider id + the provider's own id (or the URL / title).
    public var id: String
    public var providerID: String
    /// The provider's description of itself ("ComicVine Books").
    public var providerName: String
    public var title: String
    public var authors: [String]
    /// HTML or plain text, as the provider sent it.
    public var description: String?
    public var publisher: String?
    /// As sent: `2013-02-13`, `2013`, `2013-02-13T00:00:00`…
    public var publishedDate: String?
    public var series: String?
    public var seriesIndex: Double?
    public var tags: [String]
    /// Stars 0–5 as the provider reports them; `nil` or 0 when unrated.
    public var rating: Double?
    /// Codes or names, as sent.
    public var languages: [String]
    /// Type → value (values arrive as strings or numbers).
    public var identifiers: [String: String]
    public var coverURL: String?
    /// The provider's page for the book.
    public var url: String?

    public init(
        id: String, providerID: String, providerName: String, title: String, authors: [String] = [],
        description: String? = nil, publisher: String? = nil, publishedDate: String? = nil, series: String? = nil,
        seriesIndex: Double? = nil, tags: [String] = [], rating: Double? = nil, languages: [String] = [],
        identifiers: [String: String] = [:], coverURL: String? = nil, url: String? = nil
    ) {
        self.id = id
        self.providerID = providerID
        self.providerName = providerName
        self.title = title
        self.authors = authors
        self.description = description
        self.publisher = publisher
        self.publishedDate = publishedDate
        self.series = series
        self.seriesIndex = seriesIndex
        self.tags = tags
        self.rating = rating
        self.languages = languages
        self.identifiers = identifiers
        self.coverURL = coverURL
        self.url = url
    }
}

extension CWAClient {
    /// Provider searches are slow (one took 16 s for all providers; API_NOTES §1.3).
    public static let metadataSearchTimeout: TimeInterval = 90
    /// One provider at a time answers within seconds, or not at all.
    public static let providerSearchTimeout: TimeInterval = 45

    // MARK: - Request builders

    /// `POST /metadata/provider/<id>` with `{"id", "value", "initial": true, "query"}`: the server
    /// searches that one provider and returns its results (CWA source, `search_metadata.py`).
    /// It also stores `value` as the account's switch for the provider, so `value` must be the
    /// switch's current state (only active providers are searched this way).
    public static func providerSearchRequest(providerID: String, query: String) throws -> HTTPRequest {
        let body: [String: Any] = ["id": providerID, "value": true, "initial": true, "query": query]
        return HTTPRequest(
            method: .post, path: "/metadata/provider/\(Self.pathComponent(providerID))",
            body: .json(try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])),
            expects: .json, timeout: providerSearchTimeout, replaysAfterRelogin: true
        )
    }

    /// `POST /metadata/provider/<id>` with `{"id", "value"}`: turns a provider on or off for this
    /// account. (The route without an id crashes on CWA 4.0.8: its handler requires the name.)
    public static func setProviderRequest(providerID: String, active: Bool) throws -> HTTPRequest {
        let body: [String: Any] = ["id": providerID, "value": active]
        return HTTPRequest(
            method: .post, path: "/metadata/provider/\(Self.pathComponent(providerID))",
            body: .json(try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])),
            expects: .any
        )
    }

    // MARK: - Routes

    /// The providers with the account's and the admin's switches.
    public func metadataProviders() async throws -> [MetadataProvider] {
        if usesJSONAPI { return try await apiMetadataProviders() }
        let response = try await session.send(HTTPRequest(path: "/metadata/provider", expects: .json))
        let providers = try MetadataProviderParser().parse(response.body)
        let summary = providers
            .map { "\($0.id)=\($0.isSearchable ? "on" : $0.isGloballyEnabled ? "off for this account" : "off for the server")" }
            .joined(separator: ", ")
        metadataLogger.notice("GET /metadata/provider: \(providers.count, privacy: .public) providers: \(summary, privacy: .public)")
        return providers
    }

    /// Turns a provider on or off for this account.
    public func setMetadataProvider(_ providerID: String, active: Bool) async throws {
        if usesJSONAPI { return try await apiSetMetadataProvider(providerID, active: active) }
        _ = try await session.send(Self.setProviderRequest(providerID: providerID, active: active))
    }

    /// All searchable providers at once (`POST /metadata/search`). The server drops providers that
    /// fail, so the result is partial by nature. An empty query returns no results.
    public func searchMetadata(query: String) async throws -> [ProviderRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if usesJSONAPI { return try await apiSearchMetadata(query: trimmed, providerID: nil) }
        let response = try await session.send(HTTPRequest(
            method: .post, path: "/metadata/search", body: .form([FormField("query", trimmed)]),
            expects: .json, timeout: Self.metadataSearchTimeout, replaysAfterRelogin: true
        ))
        return try ProviderRecordParser().parse(response.body)
    }

    /// One provider (`POST /metadata/provider/<id>`). Call only for a provider whose switch is on.
    public func searchMetadata(query: String, providerID: String) async throws -> [ProviderRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if usesJSONAPI { return try await apiSearchMetadata(query: trimmed, providerID: providerID) }
        let response = try await session.send(try Self.providerSearchRequest(providerID: providerID, query: trimmed))
        let status = response.statusCode
        let bytes = response.body.count
        do {
            let records = try ProviderRecordParser().parse(response.body)
            // Bytes next to records: a large body with no records means the answer was not understood.
            metadataLogger.notice("POST /metadata/provider/\(providerID, privacy: .public): HTTP \(status, privacy: .public), \(bytes, privacy: .public) bytes, \(records.count, privacy: .public) records")
            return records
        } catch {
            metadataLogger.error("POST /metadata/provider/\(providerID, privacy: .public): HTTP \(status, privacy: .public), \(bytes, privacy: .public) bytes, not understood: \(LogSafe.error(error), privacy: .public) (\(String(describing: error), privacy: .private))")
            throw error
        }
    }

    static func pathComponent(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}

/// Parses `GET /metadata/provider`.
public struct MetadataProviderParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> [MetadataProvider] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw CWAError.decoding("metadata/provider: expected a JSON array")
        }
        return array.compactMap { element -> MetadataProvider? in
            guard let raw = element as? [String: Any] else { return nil }
            let object = JSONObject(raw)
            guard let id = object.string("id"), !id.isEmpty else { return nil }
            return MetadataProvider(
                id: id, name: object.string("name") ?? id,
                isActive: object.bool("active") ?? true,
                isGloballyEnabled: object.bool("globally_enabled") ?? true
            )
        }
    }
}

/// Parses provider results (`/metadata/search`, `/metadata/provider/<id>`). Lenient: identifier
/// values arrive as numbers or strings, `series_index` as a string, `rating` as a number, empty
/// strings mean "none". Results without a title are dropped.
public struct ProviderRecordParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> [ProviderRecord] {
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [] }
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw CWAError.decoding("metadata search: expected a JSON array")
        }
        var seen = Set<String>()
        var records: [ProviderRecord] = []
        for (index, element) in array.enumerated() {
            guard let raw = element as? [String: Any] else { continue }
            let object = JSONObject(raw)
            guard let title = Self.text(object.string("title")) else { continue }
            let source = object.object("source")
            let providerID = Self.text(source?.string("id")) ?? "unknown"
            let providerName = Self.text(source?.string("description")) ?? providerID
            let ownID = Self.text(object.string("id")) ?? Self.text(object.string("url")) ?? "\(index)"
            var id = "\(providerID):\(ownID)"
            if !seen.insert(id).inserted { id += "#\(index)" }
            var identifiers: [String: String] = [:]
            if let map = object.raw["identifiers"] as? [String: Any] {
                for (key, value) in map {
                    let text: String? = switch value {
                    case let value as String: value
                    case let value as NSNumber: value.stringValue
                    default: nil
                    }
                    if let text = Self.text(text), let type = Self.text(key) { identifiers[type] = text }
                }
            }
            let seriesIndex = object.double("series_index")
            records.append(ProviderRecord(
                id: id, providerID: providerID, providerName: providerName, title: title,
                authors: object.strings("authors").compactMap(Self.text),
                description: Self.text(object.string("description")),
                publisher: Self.text(object.string("publisher")),
                publishedDate: Self.text(object.string("publishedDate")),
                series: Self.text(object.string("series")),
                seriesIndex: seriesIndex.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
                tags: object.strings("tags").compactMap(Self.text),
                rating: object.double("rating").flatMap { $0 > 0 ? $0 : nil },
                languages: object.strings("languages").compactMap(Self.text),
                identifiers: identifiers,
                coverURL: Self.text(object.string("cover")),
                url: Self.text(object.string("url"))
            ))
        }
        return records
    }

    static func text(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "None" ? nil : trimmed
    }
}
