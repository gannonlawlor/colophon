import CWAClient
import Foundation
import LibraryStore
import Testing
@testable import LibrarySync

@Suite("write self-check")
struct WriteSelfCheckTests {
    /// Gatsby without a series (the preferred kind of book) next to a series book.
    func make(quirks: FakeEditingServer.Quirks = .cwa408) throws -> (FakeEditingServer, LibraryStore) {
        let server = FakeEditingServer(books: [FakeEditingServer.gatsby(), FakeEditingServer.hound()])
        server.quirks = quirks
        let store = try LibraryStore.inMemory()
        try store.upsertBooks([server.listing(server.book(25)), server.listing(server.book(10))].map(BookInput.init))
        return (server, store)
    }

    @Test func choosesABookWithoutASeries() throws {
        let (_, store) = try make()
        let plan = try #require(WriteSelfCheck.chooseBook(in: store))
        #expect(plan.bookID == 25 && !plan.hasSeries)
        #expect(plan.explanation.contains("The Great Gatsby"))
        #expect(plan.explanation.contains("series number"))
        #expect(plan.explanation.contains("not shown anywhere"))
        #expect(WriteSelfCheck.chooseBook(in: try LibraryStore.inMemory()) == nil)
    }

    @Test(arguments: [FakeEditingServer.Quirks.cwa408, .fixed])
    func passesAndLeavesTheBookAsItWas(quirks: FakeEditingServer.Quirks) async throws {
        let (server, store) = try make(quirks: quirks)
        let before = server.book(25)
        let plan = try #require(WriteSelfCheck.chooseBook(in: store))
        let outcome = await WriteSelfCheck(remote: server).run(plan)
        #expect(outcome == .passed)
        #expect(server.writes == ["series_index", "series_index"], "one change and its undo, nothing else")
        var after = server.book(25)
        #expect(after.lastModified != before.lastModified, "the modification time changes, as after any edit")
        after.lastModified = before.lastModified
        #expect(String(describing: after) == String(describing: before))
    }

    @Test func aServerThatIgnoresTheChangeFailsWithNothingChanged() async throws {
        let (server, store) = try make()
        server.afterWrite = { route, book in if route == "series_index" { book.seriesIndex = 1 } }
        let outcome = await WriteSelfCheck(remote: server).run(try #require(WriteSelfCheck.chooseBook(in: store)))
        guard case .failed(let message) = outcome else { Issue.record("expected a failure: \(outcome)"); return }
        #expect(message.contains("did not keep the change") && message.contains("Nothing was changed"))
        #expect(server.writes == ["series_index"], "nothing to undo")
    }

    @Test func aRefusedChangeFailsWithTheServerMessage() async throws {
        let (server, store) = try make()
        server.failures["series_index"] = .rejected("Nope")
        let outcome = await WriteSelfCheck(remote: server).run(try #require(WriteSelfCheck.chooseBook(in: store)))
        guard case .failed(let message) = outcome else { Issue.record("expected a failure: \(outcome)"); return }
        #expect(message.contains("Nope"))
    }

    @Test func collateralDamageIsUndoneOrReported() async throws {
        let (server, store) = try make()
        server.afterWrite = { route, book in if route == "series_index", book.seriesIndex == 2 { book.title = "Changed" } }
        let outcome = await WriteSelfCheck(remote: server).run(try #require(WriteSelfCheck.chooseBook(in: store)))
        guard case .notRestored(let message) = outcome else { Issue.record("expected notRestored: \(outcome)"); return }
        #expect(message.contains("title"), "\(message)")
        #expect(server.writes == ["series_index", "series_index"])
    }

    @Test func aRestoreThatDidNotArriveSaysWhatTheNumberWas() async throws {
        let (server, store) = try make()
        server.afterWrite = { route, book in if route == "series_index", book.seriesIndex == 1 { book.seriesIndex = 5 } }
        let outcome = await WriteSelfCheck(remote: server).run(try #require(WriteSelfCheck.chooseBook(in: store)))
        guard case .notRestored(let message) = outcome else { Issue.record("expected notRestored: \(outcome)"); return }
        #expect(message.contains("it was 1"), "\(message)")
    }

    @Test func aFormItDoesNotUnderstandStopsBeforeWriting() async throws {
        let (server, store) = try make()
        server.formOmits = ["pubdate"]
        let outcome = await WriteSelfCheck(remote: server).run(try #require(WriteSelfCheck.chooseBook(in: store)))
        guard case .failed(let message) = outcome else { Issue.record("expected a failure: \(outcome)"); return }
        #expect(message.contains("pubdate") && message.contains("Nothing was changed"))
        #expect(server.writes.isEmpty)
    }
}
