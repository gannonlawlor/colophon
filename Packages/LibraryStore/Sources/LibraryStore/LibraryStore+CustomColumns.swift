import Foundation
import GRDB

/// A custom column definition as stored (from the edit form; see `CustomColumnDefinition` in
/// CWAClient for the kinds).
public struct CustomColumnSchema: Sendable, Hashable, Identifiable {
    /// Route key, `custom_column_1`.
    public var key: String
    public var label: String
    /// `CustomColumnDefinition.Kind.name`: enumeration, integer, decimal, bool, rating, date,
    /// comments, text.
    public var kind: String
    /// Permitted values of an enumeration.
    public var options: [String]
    /// Order on the server's edit form.
    public var position: Int
    /// Text columns only: whether the column holds several values. Inferred from the stored
    /// values (CWA joins a multi-value column's items with a bare `,`), so it is `false` until
    /// some book has two values.
    public var isMultiple: Bool

    public var id: String { key }

    public init(key: String, label: String, kind: String, options: [String] = [], position: Int, isMultiple: Bool = false) {
        self.key = key
        self.label = label
        self.kind = kind
        self.options = options
        self.position = position
        self.isMultiple = isMultiple
    }
}

enum CustomColumnSQL {
    /// Orders `key` by column number (`custom_column_10` after `custom_column_9`).
    static let keyOrder = "CAST(substr(key, 15) AS INTEGER), key"
    /// A stored value with a comma not followed by a space (a multi-value join).
    static let multiValue = "instr(replace(value, ', ', ''), ',') > 0"
}

extension LibraryStore {
    /// Replaces the stored definitions when they differ (the server's form lists every column on
    /// every book, so any form is the whole set). Returns whether anything changed.
    @discardableResult
    public func replaceCustomColumnDefinitions(_ definitions: [CustomColumnSchema]) throws -> Bool {
        try writer.write { db in
            let current = try Self.customColumnDefinitions(db).map { definition -> CustomColumnSchema in
                var copy = definition
                copy.isMultiple = false
                return copy
            }
            let incoming = definitions.enumerated().map { index, definition -> CustomColumnSchema in
                var copy = definition
                copy.position = index
                copy.isMultiple = false
                return copy
            }
            guard current != incoming else { return false }
            try db.execute(sql: "DELETE FROM customColumnDefinition")
            for definition in incoming {
                let options = String(data: try JSONEncoder().encode(definition.options), encoding: .utf8) ?? "[]"
                try db.execute(sql: "INSERT INTO customColumnDefinition(key, label, kind, options, position) VALUES (?, ?, ?, ?, ?)",
                               arguments: [definition.key, definition.label, definition.kind, options, definition.position])
            }
            return true
        }
    }

    /// Stored definitions in form order, with `isMultiple` inferred from the values.
    public func customColumnDefinitions() throws -> [CustomColumnSchema] {
        try writer.read { db in try Self.customColumnDefinitions(db) }
    }

    public func observeCustomColumnDefinitions() -> AsyncThrowingStream<[CustomColumnSchema], any Error> {
        observe { db in try Self.customColumnDefinitions(db) }
    }

    /// Column keys that have a value on some book (to notice columns the definitions lack).
    public func customColumnKeysInUse() throws -> Set<String> {
        try writer.read { db in Set(try String.fetchAll(db, sql: "SELECT DISTINCT key FROM bookCustomColumn")) }
    }

    /// The values of one column with the number of books that have each (multi-value columns
    /// counted per item), for filter pickers and suggestions.
    public func customColumnValues(key: String, multiple: Bool) throws -> [FacetValue] {
        try writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT value FROM bookCustomColumn JOIN book ON book.id = bookCustomColumn.bookId
                WHERE key = ? AND book.isArchived = 0
                """, arguments: [key])
            var counts: [String: Int] = [:]
            for row in rows {
                let value: String = row["value"]
                let items = multiple
                    ? value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    : [value]
                for item in Set(items) { counts[item, default: 0] += 1 }
            }
            return counts.map { FacetValue(valueID: nil, name: $0.key, bookCount: $0.value) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    static func customColumnDefinitions(_ db: Database) throws -> [CustomColumnSchema] {
        let multiple = Set(try String.fetchAll(db, sql: "SELECT DISTINCT key FROM bookCustomColumn WHERE \(CustomColumnSQL.multiValue)"))
        return try Row.fetchAll(db, sql: "SELECT * FROM customColumnDefinition ORDER BY position").map { row in
            let key: String = row["key"]
            let kind: String = row["kind"]
            let optionsText: String = row["options"]
            let options = (try? JSONDecoder().decode([String].self, from: Data(optionsText.utf8))) ?? []
            return CustomColumnSchema(key: key, label: row["label"], kind: kind, options: options, position: row["position"],
                                      isMultiple: kind == "text" && multiple.contains(key))
        }
    }
}
