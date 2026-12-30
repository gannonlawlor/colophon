import Foundation

/// Lenient accessors over a decoded JSON object. CWA's JSON mixes types for the same field
/// (`rating` is `"8.0"` or `0.0`, `has_cover` is an int), so fields are read by coercion
/// rather than through `Decodable`.
struct JSONObject {
    let raw: [String: Any]

    init(_ raw: [String: Any]) {
        self.raw = raw
    }

    static func decode(_ data: Data, context: String) throws -> JSONObject {
        guard let value = try? JSONSerialization.jsonObject(with: data) else {
            throw CWAError.decoding("\(context): body is not JSON")
        }
        guard let object = value as? [String: Any] else {
            throw CWAError.decoding("\(context): expected a JSON object")
        }
        return JSONObject(object)
    }

    func string(_ key: String) -> String? {
        switch raw[key] {
        case let value as String: return value
        case let value as NSNumber: return value.stringValue
        default: return nil
        }
    }

    func int(_ key: String) -> Int? {
        switch raw[key] {
        case let value as NSNumber: return value.intValue
        case let value as String: return Int(value) ?? Double(value).map { Int($0) }
        default: return nil
        }
    }

    func double(_ key: String) -> Double? {
        switch raw[key] {
        case let value as NSNumber: return value.doubleValue
        case let value as String: return Double(value)
        default: return nil
        }
    }

    func bool(_ key: String) -> Bool? {
        switch raw[key] {
        case let value as NSNumber: return value.boolValue
        case let value as String: return ["true", "1", "yes"].contains(value.lowercased())
        default: return nil
        }
    }

    func strings(_ key: String) -> [String] {
        (raw[key] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    func object(_ key: String) -> JSONObject? {
        (raw[key] as? [String: Any]).map(JSONObject.init)
    }

    func objects(_ key: String) -> [JSONObject]? {
        (raw[key] as? [Any])?.compactMap { ($0 as? [String: Any]).map(JSONObject.init) }
    }
}

/// Parses `/ajax/listbooks` responses.
public struct ListBooksParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> BookListPage {
        let object = try JSONObject.decode(data, context: "listbooks")
        guard let rows = object.objects("rows") else {
            throw CWAError.unsupportedServer("listbooks response has no rows array")
        }
        // The total decides when the sync may delete local books (it must have seen them all),
        // so a listing without one is not guessed from the rows.
        guard let total = object.int("total"), total >= 0 else {
            throw CWAError.unsupportedServer("listbooks response has no total")
        }
        let books = try rows.map(parseRow)
        guard books.count <= total else {
            throw CWAError.unsupportedServer("listbooks listed \(books.count) rows of \(total)")
        }
        var page = BookListPage(
            total: total,
            totalNotFiltered: object.int("totalNotFiltered") ?? total,
            books: books
        )
        // A field only NextGen's rows have. The row itself tells, so the first sync (before the
        // server's product is stored) reads the dates correctly too.
        page.dateAddedIsLastModified = rows.contains { $0.raw["internal_identifiers"] != nil }
        return page
    }

    func parseRow(_ row: JSONObject) throws -> RemoteBook {
        guard let id = row.int("id") else { throw CWAError.decoding("listbooks row without id") }
        guard let uuid = row.string("uuid"), !uuid.isEmpty else {
            throw CWAError.decoding("listbooks row \(id) without uuid")
        }
        guard let added = row.string("atom_timestamp").flatMap(CWADateParser.parse) else {
            throw CWAError.decoding("listbooks row \(id) without a parseable atom_timestamp")
        }
        let title = row.string("title") ?? ""
        let series = row.string("series").flatMap { $0.isEmpty ? nil : $0 }
        let data = row.string("data") ?? ""
        return RemoteBook(
            id: id,
            uuid: uuid,
            title: title,
            titleSort: row.string("sort").flatMap { $0.isEmpty ? nil : $0 } ?? title,
            authors: ListSplitting.splitAuthors(row.string("authors") ?? ""),
            authorSort: row.string("author_sort") ?? "",
            series: series,
            seriesIndex: series == nil ? nil : row.double("series_index"),
            tags: ListSplitting.splitCalibreList(row.string("tags") ?? ""),
            publishers: ListSplitting.splitCalibreList(row.string("publishers") ?? ""),
            languages: ListSplitting.splitCalibreList(row.string("languages") ?? ""),
            comments: row.string("comments").flatMap { $0.isEmpty ? nil : $0 },
            hasCover: row.bool("has_cover") ?? false,
            isbn: row.string("isbn").flatMap { $0.isEmpty ? nil : $0 },
            dateAdded: added,
            path: row.string("path") ?? "",
            isArchived: row.bool("is_archived") ?? false,
            isRead: row.bool("read_status") ?? false,
            fileCount: data.isEmpty ? 0 : data.split(separator: ",", omittingEmptySubsequences: true).count,
            customColumns: customColumns(of: row)
        )
    }

    /// Non-empty `custom_column_<N>` values in column order. Labels come from `custom_extra_fill`
    /// when it lists exactly the non-empty columns (its entries carry no column key; a
    /// multi-value column has one entry per value; a date column makes CWA send it empty).
    func customColumns(of row: JSONObject) -> [CustomColumnValue] {
        let keys = row.raw.keys
            .filter { $0.hasPrefix("custom_column_") }
            .compactMap { key -> (Int, String)? in
                Int(key.dropFirst("custom_column_".count)).map { ($0, key) }
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
        let set = keys.compactMap { key -> (String, String)? in
            guard let value = row.string(key), !value.isEmpty else { return nil }
            return (key, value)
        }
        // A multi-value column contributes one entry per value: collapse consecutive repeats.
        var labels: [String?] = []
        for name in (row.objects("custom_extra_fill") ?? []).map({ $0.string("name") }) where labels.last != .some(name) {
            labels.append(name)
        }
        let useLabels = labels.count == set.count
        return set.enumerated().map { index, pair in
            CustomColumnValue(key: pair.0, label: useLabels ? labels[index] : nil, value: pair.1)
        }
    }
}

/// Parses `/ajax/book/<uuid>` (HTTP Basic).
public struct BookDetailsParser: Sendable {
    public init() {}

    /// Returns `nil` for the empty 200 body CWA sends for an unknown uuid.
    public func parse(_ data: Data) throws -> RemoteBookDetails? {
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return nil }
        let object: JSONObject
        do {
            object = try JSONObject.decode(data, context: "ajax/book")
        } catch {
            // Calibre-Web writes this JSON with a text template and escapes almost nothing.
            guard let repaired = Self.escapingTemplateStrings(data) else { throw error }
            object = try JSONObject.decode(repaired, context: "ajax/book")
        }
        guard let id = object.int("application_id"), let uuid = object.string("uuid") else {
            throw CWAError.decoding("ajax/book without application_id or uuid")
        }
        let metadata = object.object("format_metadata")
        let formats = object.strings("formats").map { name -> RemoteFormat in
            let info = metadata?.object(name) ?? metadata?.object(name.uppercased())
            let size = info?.double("size").map { Int64($0) }
            let modified = info?.string("mtime").flatMap(CWADateParser.parse)
            return RemoteFormat(format: name, size: size, modified: modified)
        }
        // 0–10 scale; 0 means unrated.
        let rating = object.double("rating").map { Int($0.rounded()) }.flatMap { $0 > 0 ? $0 : nil }
        return RemoteBookDetails(
            id: id,
            uuid: uuid,
            pubdate: object.string("pubdate").flatMap(CWADateParser.parsePublicationDate),
            rating: rating,
            lastModified: object.string("last_modified").flatMap(CWADateParser.parse),
            formats: formats,
            languageCodes: object.strings("languages"),
            tags: object.strings("tags"),
            authors: object.strings("authors").map(ListSplitting.authorName),
            dateAdded: object.string("timestamp").flatMap(CWADateParser.parse)
        )
    }
}

extension BookDetailsParser {
    /// Makes Calibre-Web's `/ajax/book` answer valid JSON. Its template (`json.txt`) puts every value
    /// on a line of its own, so a string runs from its opening quote to the last quote of the line,
    /// and what is between is escaped again. Only the description can span lines: it ends at the
    /// template's next key, and is left out (the listing has it).
    static func escapingTemplateStrings(_ data: Data) -> Data? {
        var text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        if let start = text.range(of: "\n  \"comments\": \""),
           let end = text.range(of: "\",\n  \"tags\": [", options: .backwards, range: start.upperBound..<text.endIndex) {
            text.removeSubrange(start.upperBound..<end.lowerBound)
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            // `"key": "value",` or a list item `"value",`
            guard let match = line.wholeMatch(of: /(\s*(?:"[A-Za-z0-9_]+": ?)?)"(.*)"(,?\s*)/) else { return String(line) }
            // Attribute and element escapes are Jinja's HTML escaping, applied to what it does escape.
            guard let quoted = try? JSONEncoder().encode(String(match.output.2)) else { return String(line) }
            return String(match.output.1) + String(decoding: quoted, as: UTF8.self) + String(match.output.3)
        }
        return Data(lines.joined(separator: "\n").utf8)
    }
}

/// `GET /health`.
public struct HealthParser: Sendable {
    public init() {}

    /// The raw version string (`"CWA/v4.0.8"`). Throws `unsupportedServer` when the body is not
    /// CWA's health JSON.
    public func parse(_ data: Data) throws -> String {
        guard let object = try? JSONObject.decode(data, context: "health"),
              let version = object.string("version"), !version.isEmpty
        else {
            throw CWAError.unsupportedServer("/health did not return CWA's status JSON")
        }
        return version
    }
}
