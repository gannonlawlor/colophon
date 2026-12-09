import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import LibrarySync

/// Custom columns through the same save pipeline as fields, one test per column type.
@Suite("book editor: custom columns")
struct CustomColumnEditorTests {
    let server: FakeEditingServer
    let store: LibraryStore
    let editor: BookEditor

    static let definitions = [
        CustomColumnDefinition(key: "custom_column_1", label: "Mood", kind: .enumeration(options: ["Happy", "Sad", "Tense"])),
        CustomColumnDefinition(key: "custom_column_2", label: "Times Read", kind: .integer),
        CustomColumnDefinition(key: "custom_column_3", label: "Genre", kind: .text),
        CustomColumnDefinition(key: "custom_column_4", label: "Finished", kind: .bool),
        CustomColumnDefinition(key: "custom_column_5", label: "Price", kind: .decimal),
        CustomColumnDefinition(key: "custom_column_6", label: "Acquired", kind: .date),
        CustomColumnDefinition(key: "custom_column_7", label: "Notes", kind: .comments),
        CustomColumnDefinition(key: "custom_column_8", label: "My Rating", kind: .rating),
        CustomColumnDefinition(key: "custom_column_9", label: "Source", kind: .text),
    ]

    init() throws {
        var gatsby = FakeEditingServer.gatsby()
        gatsby.columns = ["custom_column_1": "Tense", "custom_column_2": "2", "custom_column_3": "Horror,Epistolary",
                          "custom_column_4": "True", "custom_column_5": "4.99", "custom_column_6": "2024-10-31",
                          "custom_column_7": "<p>Read in <b>one</b> sitting.</p>", "custom_column_8": "9",
                          "custom_column_9": "Project Gutenberg"]
        var hound = FakeEditingServer.hound()
        hound.columns = ["custom_column_3": "Mystery"]
        server = FakeEditingServer(books: [gatsby, hound])
        server.columnDefinitions = Self.definitions
        server.multipleColumns = ["custom_column_3"]
        store = try LibraryStore.inMemory()
        try store.upsertBooks([server.listing(server.book(25)), server.listing(server.book(10))].map(BookInput.init))
        editor = BookEditor(remote: server, store: store)
    }

    func load(_ id: Int = 25) async throws -> (BookMetadata, [EditableColumn]) {
        let snapshot = try await editor.load(bookID: id, titleHints: [])
        return (snapshot.metadata, editor.editableColumns(snapshot.form))
    }

    func save(_ key: String, _ value: String) async throws -> (SaveReport, [EditableColumn]) {
        let (base, columns) = try await load()
        var edited = base
        edited.customColumns[key] = value
        let report = await editor.save(bookID: 25, base: base, edited: edited, columns: columns)
        return (report, columns)
    }

    @Test func loadingStoresDefinitionsAndInfersMultipleValues() async throws {
        let (base, columns) = try await load()
        #expect(columns.map(\.label) == Self.definitions.map(\.label))
        #expect(columns.first { $0.key == "custom_column_3" }?.isMultiple == true)
        #expect(columns.first { $0.key == "custom_column_9" }?.isMultiple == false)
        #expect(base.customColumns["custom_column_8"] == "9")
        #expect(try store.customColumnDefinitions().map(\.kind) == ["enumeration", "integer", "text", "bool", "decimal", "date", "comments", "rating", "text"])
    }

    @Test(arguments: [
        ("custom_column_1", "Happy", "Happy"),
        ("custom_column_1", "", nil),
        ("custom_column_2", "3", "3"),
        ("custom_column_3", "Horror,Gothic", "Horror,Gothic"),
        ("custom_column_3", "Epistolary,Horror,Gothic", "Epistolary,Horror,Gothic"),
        ("custom_column_4", "False", "False"),
        ("custom_column_4", "", nil),
        ("custom_column_5", "12.5", "12.5"),
        ("custom_column_6", "2025-01-02", "2025-01-02"),
        ("custom_column_6", "", nil),
        ("custom_column_7", "<p>Second <i>reading</i>.</p>", "<p>Second <i>reading</i>.</p>"),
        ("custom_column_8", "7", "7"),
        ("custom_column_8", "", nil),
        ("custom_column_9", "Standard Ebooks, 2021", "Standard Ebooks, 2021"),
    ] as [(String, String, String?)])
    func eachTypeSavesAndVerifies(key: String, value: String, stored: String?) async throws {
        let (report, _) = try await save(key, value)
        #expect(report.columns == [key: .saved], "\(report.columns)")
        #expect(report.allSaved)
        #expect(report.unexpectedChanges.isEmpty, "\(report.unexpectedChanges)")
        #expect(server.writes == [key])
        #expect(server.book(25).columns[key] == stored)
        let detail = try #require(try store.bookDetail(id: 25))
        #expect(detail.customColumns.first { $0.key == key }?.value == stored, "written through to the store")
    }

    @Test func routeValuesAreTheServersFormat() async throws {
        _ = try await save("custom_column_8", "7")
        #expect(server.book(25).columns["custom_column_8"] == "7", "3.5 stars was sent and doubled")
        _ = try await save("custom_column_3", "Horror,Gothic")
        #expect(server.book(25).columns["custom_column_3"] == "Horror,Gothic")
    }

    @Test(arguments: [
        ("custom_column_1", "tense"),
        ("custom_column_2", "2.5"),
        ("custom_column_4", "maybe"),
        ("custom_column_5", "lots"),
        ("custom_column_6", "2023-02-29"),
        ("custom_column_7", "<table><tr><td>x</td></tr></table>"),
        ("custom_column_8", "12"),
    ])
    func invalidValuesAreNotSent(key: String, value: String) async throws {
        let (report, _) = try await save(key, value)
        #expect(report.columns[key]?.isFailure == true)
        #expect(server.writes.isEmpty, "the server would have stored it without complaint")
    }

    @Test func aMultiValueItemThatWouldRenameAnotherBooksValueIsRefused() async throws {
        let (report, _) = try await save("custom_column_3", "Horror,mystery")
        #expect(report.columns["custom_column_3"]?.isFailure == true)
        if case .failed(let message) = report.columns["custom_column_3"] { #expect(message.contains("Mystery")) }
        #expect(server.writes.isEmpty)
    }

    @Test func aColumnChangedOnTheServerMeanwhileIsNotOverwritten() async throws {
        let (base, columns) = try await load()
        server.update(25) { $0.columns["custom_column_2"] = "5" }
        var edited = base
        edited.customColumns["custom_column_2"] = "3"
        edited.customColumns["custom_column_1"] = "Sad"
        let report = await editor.save(bookID: 25, base: base, edited: edited, columns: columns)
        #expect(report.columns["custom_column_2"]?.isFailure == true)
        #expect(report.columns["custom_column_1"] == .saved)
        #expect(server.book(25).columns["custom_column_2"] == "5")
    }

    @Test func aValueTheServerDidNotKeepIsReportedNotAssumed() async throws {
        let (base, columns) = try await load()
        server.afterWrite = { route, book in
            if route == "custom_column_9" { book.columns["custom_column_9"] = "Something else" }
        }
        var edited = base
        edited.customColumns["custom_column_9"] = "Standard Ebooks"
        let report = await editor.save(bookID: 25, base: base, edited: edited, columns: columns)
        guard case .failed(let message) = report.columns["custom_column_9"] else {
            Issue.record("expected a failure, got \(String(describing: report.columns["custom_column_9"]))")
            return
        }
        #expect(message.contains("Something else"))
        #expect(!report.allSaved)
        #expect(report.failedColumns == ["custom_column_9"])
    }

    @Test func fieldsAndColumnsSaveTogetherAndTheFullFormKeepsColumns() async throws {
        let (base, columns) = try await load()
        var edited = base
        edited.title = "The Great Gatsby (Annotated)"
        edited.pubdate = PublicationDate(year: 1925, month: 4, day: 11) // full form
        edited.customColumns["custom_column_2"] = "4"
        let progress = ColumnLog()
        let report = await editor.save(bookID: 25, base: base, edited: edited, columns: columns,
                                       columnProgress: { progress.record($0, $1) })
        #expect(report.allSaved, "\(report)")
        #expect(report.unexpectedChanges.isEmpty, "\(report.unexpectedChanges)")
        #expect(server.writes == ["title", "custom_column_2", "form"])
        #expect(progress.states("custom_column_2") == [.pending, .saving, .saved])
        let book = server.book(25)
        #expect(book.columns["custom_column_8"] == "9", "the form re-sent the rating column as stars")
        #expect(book.columns["custom_column_3"] == "Horror,Epistolary")
        #expect(book.columns["custom_column_2"] == "4")
    }

    @Test func unchangedColumnsAreNotSent() async throws {
        let (base, columns) = try await load()
        var edited = base
        edited.customColumns["custom_column_3"] = "Epistolary, Horror" // same items
        edited.customColumns["custom_column_5"] = "4.990"
        let report = await editor.save(bookID: 25, base: base, edited: edited, columns: columns)
        #expect(report.columns.isEmpty)
        #expect(server.writes.isEmpty)
    }
}

final class ColumnLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(String, FieldSaveState)] = []
    func record(_ key: String, _ state: FieldSaveState) { lock.withLock { log.append((key, state)) } }
    func states(_ key: String) -> [FieldSaveState] { lock.withLock { log.filter { $0.0 == key }.map(\.1) } }
}
