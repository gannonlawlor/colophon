import Foundation
import GRDB
import Testing
@testable import LibraryStore

@Suite("store: custom columns")
struct CustomColumnStoreTests {
    let store: LibraryStore

    init() throws {
        store = try LibraryStore.inMemory()
        var books = Sample.books
        func set(_ id: Int, _ values: [(String, String)]) {
            let index = books.firstIndex { $0.id == id }!
            books[index].customColumns = values.map { CustomColumnInput(key: $0.0, label: nil, value: $0.1) }
        }
        set(2, [("custom_column_1", "Happy"), ("custom_column_3", "Romance"), ("custom_column_4", "False"), ("custom_column_10", "x")])
        set(3, [("custom_column_1", "Happy"), ("custom_column_3", "Romance,Satire"), ("custom_column_4", "True")])
        set(10, [("custom_column_1", "Tense"), ("custom_column_3", "Mystery"), ("custom_column_9", "London, 1902")])
        set(20, [("custom_column_3", "Romance")]) // archived
        try store.upsertBooks(books)
    }

    static let definitions = [
        CustomColumnSchema(key: "custom_column_1", label: "Mood", kind: "enumeration", options: ["Happy", "Sad", "Tense"], position: 0),
        CustomColumnSchema(key: "custom_column_3", label: "Genre", kind: "text", position: 1),
        CustomColumnSchema(key: "custom_column_4", label: "Finished", kind: "bool", position: 2),
        CustomColumnSchema(key: "custom_column_9", label: "Source", kind: "text", position: 3),
        CustomColumnSchema(key: "custom_column_10", label: "Ten", kind: "text", position: 4),
    ]

    @Test func definitionsAreStoredOnceAndMultiplesInferred() throws {
        #expect(try store.customColumnDefinitions().isEmpty)
        #expect(try store.replaceCustomColumnDefinitions(Self.definitions))
        #expect(try !store.replaceCustomColumnDefinitions(Self.definitions), "unchanged definitions are not rewritten")
        let stored = try store.customColumnDefinitions()
        #expect(stored.map(\.label) == ["Mood", "Genre", "Finished", "Source", "Ten"])
        #expect(stored[0].options == ["Happy", "Sad", "Tense"])
        #expect(stored.first { $0.label == "Genre" }?.isMultiple == true, "Romance,Satire")
        #expect(stored.first { $0.label == "Source" }?.isMultiple == false, "London, 1902 is one value")
        #expect(stored.first { $0.label == "Mood" }?.isMultiple == false, "only text columns")
        #expect(try store.customColumnKeysInUse() == ["custom_column_1", "custom_column_3", "custom_column_4", "custom_column_9", "custom_column_10"])
    }

    @Test func detailOrdersColumnsByNumber() throws {
        let detail = try #require(try store.bookDetail(id: 2))
        #expect(detail.customColumns.map(\.key) == ["custom_column_1", "custom_column_3", "custom_column_4", "custom_column_10"])
    }

    @Test func valuesWithCountsSplitMultiValueItems() throws {
        let genre = try store.customColumnValues(key: "custom_column_3", multiple: true)
        #expect(genre.map(\.name) == ["Mystery", "Romance", "Satire"])
        #expect(genre.first { $0.name == "Romance" }?.bookCount == 2, "the archived book is not counted")
        let source = try store.customColumnValues(key: "custom_column_9", multiple: false)
        #expect(source.map(\.name) == ["London, 1902"])
    }

    @Test func filtersMatchValuesAndItems() throws {
        func ids(_ columns: [String: Set<String>]) throws -> Set<Int> {
            var query = BookQuery()
            query.filter.customColumns = columns
            return Set(try store.books(matching: query).map(\.id))
        }
        #expect(try ids(["custom_column_1": ["Happy"]]) == [2, 3])
        #expect(try ids(["custom_column_1": ["Happy", "Tense"]]) == [2, 3, 10])
        #expect(try ids(["custom_column_3": ["Satire"]]) == [3], "an item of a multi-value column")
        #expect(try ids(["custom_column_3": ["Romance"]]) == [2, 3])
        #expect(try ids(["custom_column_3": ["Roman"]]) == [], "whole items only")
        #expect(try ids(["custom_column_1": ["Happy"], "custom_column_4": ["True"]]) == [3], "columns combine with AND")
        #expect(try ids(["custom_column_9": ["London, 1902"]]) == [10])
        var query = BookQuery()
        query.filter.customColumns = ["custom_column_3": ["Romance"]]
        query.filter.archived = .include
        #expect(Set(try store.books(matching: query).map(\.id)) == [2, 3, 20])
    }

    @Test func migrationFromPhase4KeepsData() throws {
        let queue = try DatabaseQueue()
        var migrator = Schema.migrator
        try migrator.migrate(queue, upTo: "v2")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO book(id, uuid, title, titleSort, authorSort, authorsDisplay, hasCover, path, dateAdded, isArchived, isRead,
                                 fileCount, listingHash, seenGeneration)
                VALUES (1, 'u1', 'Kept', 'Kept', '', '', 0, '', '2026-01-01 00:00:00.000', 0, 0, 1, '', 0)
                """)
        }
        migrator = Schema.migrator
        try migrator.migrate(queue)
        let migrated = try LibraryStore(writer: queue)
        #expect(try migrated.books(ids: [1]).map(\.title) == ["Kept"])
        #expect(try migrated.replaceCustomColumnDefinitions(Self.definitions))
    }
}
