import Foundation
import Testing
@testable import CWAClient

/// Custom columns against the live local test server, as the `editor` account: one round trip per
/// column type through `/ajax/editbooks/custom_column_N` with the values `CustomColumnRules`
/// produces, clearing, and a no-op full form. Dracula has a value in every seeded column
/// (test-server/seed.py); everything is put back and verified.
@Suite(
    "CWA custom column contract (live local test server)",
    .serialized,
    .enabled(if: ContractEnvironment.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct CWACustomColumnContractTests {
    func client() async throws -> CWAClient {
        try await ContractContext.shared.client()
    }

    func dracula(_ client: CWAClient) async throws -> BookSnapshot {
        let page = try await client.listBooks(offset: 0, limit: 100, search: "Dracula")
        let id = try #require(page.books.first { $0.title == "Dracula" }, "seed book Dracula is missing").id
        return try await client.snapshot(bookID: id, titleHints: ["Dracula"], includeForm: true)
    }

    struct Column {
        var definition: CustomColumnDefinition
        var multiple: Bool
    }

    func columns(_ snapshot: BookSnapshot) throws -> [String: Column] {
        let form = try #require(snapshot.form)
        var result: [String: Column] = [:]
        for definition in form.customColumns {
            let value = snapshot.metadata.customColumns[definition.key] ?? ""
            result[definition.label] = Column(definition: definition,
                                              multiple: definition.kind == .text && CustomColumnRules.looksMultiple(listingValues: [value]))
        }
        return result
    }

    /// Sends a listing value through the route the way the editor does; the re-read decides.
    func write(_ column: Column, _ value: String, bookID: Int, client: CWAClient) async throws -> String {
        let route = CustomColumnRules.routeValue(column.definition.kind, multiple: column.multiple, value)
        do {
            _ = try await client.editCustomColumn(key: column.definition.key, bookID: bookID, value: route)
        } catch CWAError.decoding, CWAError.server {
            // Some kinds answer with an empty body; the re-read decides.
        }
        let now = try await client.snapshot(bookID: bookID, titleHints: ["Dracula"], includeForm: false)
        return now.metadata.customColumns[column.definition.key] ?? ""
    }

    func restore(_ original: BookSnapshot, client: CWAClient) async throws {
        let now = try await client.snapshot(bookID: original.bookID, titleHints: ["Dracula"], includeForm: false)
        for (_, column) in try columns(original) {
            let key = column.definition.key
            let want = original.metadata.customColumns[key] ?? ""
            let have = now.metadata.customColumns[key] ?? ""
            if want != have {
                _ = try? await write(column, want, bookID: original.bookID, client: client)
            }
        }
    }

    @Test func everyColumnTypeRoundTripsAndClears() async throws {
        let client = try await client()
        let original = try await dracula(client)
        let columns = try columns(original)
        #expect(columns.count == 9, "seed.py defines nine columns: \(columns.keys.sorted())")
        #expect(columns["Genre"]?.multiple == true)
        #expect(columns["Source"]?.multiple == false)
        let id = original.bookID

        var failure: (any Error)?
        do {
            let cases: [(String, String, String)] = [
                ("Mood", "Happy", "Happy"),
                ("Times Read", "3", "3"),
                ("Genre", "Horror,Gothic,Epistolary", "Horror,Gothic,Epistolary"),
                ("Finished", "False", "False"),
                ("Price", "12.75", "12.75"),
                ("Acquired", "2025-02-03", "2025-02-03"),
                ("Notes", "<p>Second <i>reading</i>.</p>", "<p>Second <i>reading</i>.</p>"),
                ("My Rating", "7", "7"),
                ("Source", "Standard Ebooks, 2021", "Standard Ebooks, 2021"),
            ]
            for (label, value, expected) in cases {
                let column = try #require(columns[label])
                let stored = try await write(column, value, bookID: id, client: client)
                #expect(CustomColumnRules.isEqual(column.definition.kind, multiple: column.multiple, stored, expected),
                        "\(label): sent \(value), stored \(stored)")
            }
            for label in ["Mood", "Finished", "Acquired", "My Rating", "Genre", "Notes", "Price"] {
                let column = try #require(columns[label])
                let stored = try await write(column, "", bookID: id, client: client)
                #expect(stored.isEmpty, "\(label) cleared, stored \(stored)")
            }
        } catch {
            failure = error
        }
        try await restore(original, client: client)
        if let failure { throw failure }

        let final = try await client.snapshot(bookID: id, titleHints: ["Dracula"], includeForm: true)
        #expect(final.metadata.customColumns == original.metadata.customColumns, "every column is back")
        #expect(final.listing == original.listing)
        await ContractContext.shared.saveCookies()
    }

    @Test func theRouteStoresInvalidValuesSoTheAppMustValidate() async throws {
        let client = try await client()
        let original = try await dracula(client)
        let columns = try columns(original)
        let mood = try #require(columns["Mood"])
        let acquired = try #require(columns["Acquired"])
        var failure: (any Error)?
        if ContractEnvironment.usesJSONAPI {
            for (column, value) in [(mood, "Ecstatic"), (acquired, "2023-02-29")] {
                let error = await #expect(throws: CWAError.self) {
                    _ = try await write(column, value, bookID: original.bookID, client: client)
                }
                guard case .rejected = error else { Issue.record("CWA 5 refuses \(value) with a reason, got \(String(describing: error))"); continue }
            }
            return
        }
        do {
            #expect(CustomColumnRules.validate(mood.definition.kind, multiple: false, "Ecstatic") != nil)
            let stored = try await write(mood, "Ecstatic", bookID: original.bookID, client: client)
            #expect(stored == "Ecstatic", "the server keeps a value outside the enumeration")
            #expect(CustomColumnRules.validate(acquired.definition.kind, multiple: false, "2023-02-29") != nil)
            let date = try await write(acquired, "2023-02-29", bookID: original.bookID, client: client)
            if ContractEnvironment.expectedVersion.product == .nextGen {
                #expect(date.isEmpty, "NextGen shows no date for an impossible one, stored \(date)")
            } else {
                #expect(date.hasPrefix("0101-01-01"), "an impossible date becomes calibre's placeholder, stored \(date)")
            }
        } catch {
            failure = error
        }
        try await restore(original, client: client)
        if let failure { throw failure }
        let final = try await client.snapshot(bookID: original.bookID, titleHints: ["Dracula"], includeForm: false)
        #expect(final.metadata.customColumns == original.metadata.customColumns)
        await ContractContext.shared.saveCookies()
    }

    @Test(.enabled(if: !ContractEnvironment.usesJSONAPI, "CWA 5 has no form; values come with the book"))
    func theEditFormShowsEveryValueInItsOwnFormat() async throws {
        let client = try await client()
        let original = try await dracula(client)
        let form = try #require(original.form)
        #expect(form.value(of: "custom_column_8") == "4.5", "stars, while the listing has 9")
        #expect(original.metadata.customColumns["custom_column_8"] == "9")
        let genre = form.value(of: "custom_column_3").map { CustomColumnRules.items($0.replacingOccurrences(of: "\n", with: " ")) }
        #expect(genre == ["Horror", "Epistolary"], "comma-separated; NextGen puts each on its own line")
        #expect(original.metadata.customColumns["custom_column_3"] == "Horror,Epistolary")
        #expect(form.value(of: "custom_column_4") == "True")
        await ContractContext.shared.saveCookies()
    }
}
