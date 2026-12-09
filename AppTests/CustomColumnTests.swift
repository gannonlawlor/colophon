import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

@Suite("custom columns: editor")
@MainActor
struct CustomColumnEditorModelTests {
    nonisolated static let columns = [
        EditableColumn(definition: CustomColumnDefinition(key: "custom_column_1", label: "Mood", kind: .enumeration(options: ["Happy", "Sad"]))),
        EditableColumn(definition: CustomColumnDefinition(key: "custom_column_3", label: "Genre", kind: .text), isMultiple: true),
        EditableColumn(definition: CustomColumnDefinition(key: "custom_column_8", label: "My Rating", kind: .rating)),
    ]

    final class Calls: @unchecked Sendable {
        let lock = NSLock()
        var columns: [[EditableColumn]] = []
        var edited: [BookMetadata] = []
    }

    func model(_ calls: Calls, report: @escaping @Sendable (BookMetadata) -> SaveReport) -> MetadataEditorViewModel {
        var metadata = MetadataEditorTests.original
        metadata.customColumns = ["custom_column_1": "Happy", "custom_column_3": "Horror,Gothic", "custom_column_8": "9"]
        let loaded = metadata
        let service = MetadataEditorService(
            load: { _, _ in
                var snapshot = MetadataEditorTests.snapshot(loaded)
                snapshot.listing.customColumns = loaded.customColumns.map { CustomColumnValue(key: $0.key, label: nil, value: $0.value) }
                return snapshot
            },
            save: { _, _, edited, columns, _, columnProgress in
                calls.lock.withLock { calls.columns.append(columns); calls.edited.append(edited) }
                columnProgress("custom_column_8", .saving)
                return report(edited)
            },
            columns: { _ in Self.columns }
        )
        return MetadataEditorViewModel(bookID: 7, titleHint: "Emma", service: service, vocabulary: EditorVocabulary())
    }

    @Test func columnEditsAreChangesAndSaveWithTheFields() async {
        let calls = Calls()
        let model = model(calls) { edited in
            SaveReport(fields: [:], columns: ["custom_column_8": .saved], final: MetadataEditorTests.snapshot(edited))
        }
        await model.load()
        #expect(model.columns.map(\.label) == ["Mood", "Genre", "My Rating"])
        #expect(!model.hasChanges)
        model.setColumnValue("Gothic,Horror", for: Self.columns[1])
        #expect(model.columnChanges.isEmpty, "the same items in another order")
        model.setColumnValue("7", for: Self.columns[2])
        #expect(model.columnChanges.map(\.key) == ["custom_column_8"])
        #expect(model.changes.isEmpty)
        #expect(model.canSave)
        let closed = await model.save()
        #expect(closed)
        #expect(calls.lock.withLock { calls.edited.first?.customColumns["custom_column_8"] } == "7")
        #expect(calls.lock.withLock { calls.columns.first?.count } == 3)
        #expect(model.state(of: Self.columns[2]) == .saved)
        #expect(model.saveSummary == "Saved.")
    }

    @Test func invalidColumnValuesBlockSaving() async {
        let model = model(Calls()) { _ in SaveReport() }
        await model.load()
        model.setColumnValue("Ecstatic", for: Self.columns[0])
        #expect(model.columnErrors["custom_column_1"] != nil)
        #expect(!model.canSave)
        model.setColumnValue("", for: Self.columns[0])
        #expect(model.columnErrors.isEmpty, "clearing is allowed")
        #expect(model.canSave)
    }

    @Test func aFailedColumnKeepsItsEditAndIsNamedInTheSummary() async {
        let model = model(Calls()) { edited in
            var observed = edited
            observed.customColumns["custom_column_1"] = "Happy"
            return SaveReport(columns: ["custom_column_1": .failed("The server has “Happy” instead.")],
                              final: MetadataEditorTests.snapshot(observed))
        }
        await model.load()
        model.setColumnValue("Sad", for: Self.columns[0])
        let closed = await model.save()
        #expect(!closed)
        #expect(model.columnValue(Self.columns[0]) == "Sad", "still dirty for a retry")
        #expect(model.saveSummary == "Not saved: Mood.")
    }
}

@Suite("custom columns: display and filters")
struct CustomColumnDisplayTests {
    func schema(_ kind: String, multiple: Bool = false) -> CustomColumnSchema {
        CustomColumnSchema(key: "custom_column_1", label: "X", kind: kind, position: 0, isMultiple: multiple)
    }

    @Test func valuesReadNaturally() {
        #expect(CustomColumnDisplay.content("True", schema: schema("bool")) == .text("Yes"))
        #expect(CustomColumnDisplay.content("False", schema: schema("bool")) == .text("No"))
        #expect(CustomColumnDisplay.content("9", schema: schema("rating")) == .text("★★★★½"))
        #expect(CustomColumnDisplay.content("Horror,Epistolary", schema: schema("text", multiple: true)) == .text("Horror, Epistolary"))
        #expect(CustomColumnDisplay.content("Horror,Epistolary", schema: schema("text")) == .text("Horror,Epistolary"))
        #expect(CustomColumnDisplay.content("<p>x</p>", schema: schema("comments")) == .html("<p>x</p>"))
        #expect(CustomColumnDisplay.content("9", schema: nil) == .text("9"), "unknown types are shown as sent")
        if case .text(let date) = CustomColumnDisplay.content("2024-10-31", schema: schema("date")) {
            #expect(date.contains("2024") && !date.contains("-"), "\(date)")
        } else {
            Issue.record("a date is text")
        }
    }

    @Test func columnFiltersBecomeChipsAndStoreFilters() {
        var filters = FilterSelection()
        filters.toggleColumn("custom_column_1", .init(value: "Happy", label: "Mood: Happy"))
        filters.toggleColumn("custom_column_4", .init(value: "True", label: "Finished: Yes"))
        #expect(filters.chips.map(\.label) == ["Mood: Happy", "Finished: Yes"])
        #expect(filters.bookFilter().customColumns == ["custom_column_1": ["Happy"], "custom_column_4": ["True"]])
        filters.remove(filters.chips[0])
        #expect(filters.bookFilter().customColumns == ["custom_column_4": ["True"]])
        filters.clearAll()
        #expect(filters.isEmpty)
    }

    @Test func onlyColumnsWithRepeatedValuesAreFilterable() {
        #expect(FilterSheet.isFilterable(schema("enumeration")))
        #expect(FilterSheet.isFilterable(schema("bool")))
        #expect(FilterSheet.isFilterable(schema("text")))
        #expect(!FilterSheet.isFilterable(schema("comments")))
        #expect(!FilterSheet.isFilterable(schema("date")))
    }
}
