import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import Testing
@testable import Colophon

@Suite("ISBN scan and wishlist")
@MainActor
struct ISBNLookupModelTests {
    nonisolated static let dracula = try! ISBN("9780141439846")
    nonisolated static let unknown = try! ISBN("9780000000002")

    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var lookups = 0
        func count() { lock.withLock { lookups += 1 } }
    }

    func store() throws -> LibraryStore {
        let store = try LibraryStore.inMemory()
        try store.upsertBooks([
            BookInput(id: 7, uuid: "u7", title: "Dracula", titleSort: "Dracula", authors: ["Bram Stoker"], authorSort: "Stoker, Bram",
                      dateAdded: Date(timeIntervalSince1970: 1_790_000_000)),
            BookInput(id: 8, uuid: "u8", title: "Emma", titleSort: "Emma", authors: ["Jane Austen"], authorSort: "Austen, Jane",
                      dateAdded: Date(timeIntervalSince1970: 1_790_000_100)),
        ])
        try store.setIdentifiers([(type: "isbn", value: "978-0-14-143984-6")], bookID: 7)
        return store
    }

    func model(_ store: LibraryStore, box: Box = Box(), records: [ProviderRecord] = [], fails: Bool = false) -> ISBNLookupModel {
        var service = ISBNLookupService.live(store: store, fetch: nil)
        service.lookup = { _ in
            box.count()
            if fails { throw CWAError.network(.init(code: URLError.notConnectedToInternet.rawValue, description: "offline")) }
            return records
        }
        return ISBNLookupModel(service: service)
    }

    static let records = [
        ProviderRecord(id: "a", providerID: "google", providerName: "Google", title: "Unrelated", authors: []),
        ProviderRecord(id: "b", providerID: "ibdb", providerName: "IBDB", title: "The Unwritten Book", authors: ["Nobody Atall"],
                       publisher: "Penguin", publishedDate: "2003-05-01", identifiers: ["isbn": "978-0-00-000000-2"],
                       coverURL: "https://example.invalid/c.jpg"),
        ProviderRecord(id: "c", providerID: "kobo", providerName: "Kobo", title: "  ", authors: ["Blank"]),
    ]

    @Test func typedProblemsAreShownAndNothingStarts() throws {
        let box = Box()
        let model = model(try store(), box: box)
        model.entry = "978-0-14-143984-7"
        model.submitEntry()
        #expect(model.entryProblem?.contains("check digit") == true)
        #expect(model.isbn == nil)
        #expect(!model.scanned("4006381333931"), "a pen's barcode")
        #expect(model.entryProblem?.contains("not an ISBN") == true)
        #expect(box.lookups == 0)
    }

    @Test func aBookInTheLibraryIsShownWithoutALookup() async throws {
        let box = Box()
        let model = model(try store(), box: box)
        model.entry = "014143984X"
        model.submitEntry()
        #expect(model.isbn == Self.dracula)
        #expect(model.libraryBooks.map(\.id) == [7])
        #expect(!model.isSearching)
        #expect(box.lookups == 0)
        model.lookUp()
        await waitUntil { !model.isSearching }
        #expect(box.lookups == 1, "Look Up Anyway")
    }

    @Test func unknownISBNIsLookedUpRankedAndAdded() async throws {
        let store = try store()
        let model = model(store, records: Self.records)
        #expect(model.scanned(Self.unknown.isbn13))
        await waitUntil { !model.isSearching }
        #expect(model.candidates.map(\.id) == ["b", "a"], "ISBN carrier first; blank title dropped")
        #expect(model.title == "The Unwritten Book")
        #expect(model.authors == "Nobody Atall")
        #expect(model.possibleMatches.isEmpty)
        model.note = "signed copy"
        model.addToWishlist()
        let item = try #require(model.added?.item)
        #expect(item.publisher == "Penguin" && item.year == 2003 && item.coverURL == "https://example.invalid/c.jpg")
        #expect(item.note == "signed copy" && !item.isAcquired)
        #expect(!model.canAdd, "added once")

        // Scanning it again finds it on the wishlist without another lookup.
        let again = self.model(store)
        again.scanned(Self.unknown.isbn13)
        #expect(again.existing?.id == item.id)
        #expect(!again.isSearching)
    }

    @Test func otherEditionIsFlaggedAndChoosingAnotherRecordRefills() async throws {
        let records = [
            ProviderRecord(id: "e", providerID: "google", providerName: "Google", title: "Emma", authors: ["Jane Austen"]),
            ProviderRecord(id: "f", providerID: "ibdb", providerName: "IBDB", title: "Emma: A Graphic Novel", authors: ["Someone Else"]),
        ]
        let model = model(try store(), records: records)
        model.scanned(Self.unknown.isbn13)
        await waitUntil { !model.isSearching }
        #expect(model.possibleMatches.map(\.id) == [8], "same title and author, different ISBN")
        model.choose(records[1])
        #expect(model.title == "Emma: A Graphic Novel")
        #expect(model.possibleMatches.isEmpty)
    }

    @Test func lookupFailureStillAllowsATypedTitle() async throws {
        let model = model(try store(), fails: true)
        model.scanned(Self.unknown.isbn13)
        await waitUntil { !model.isSearching }
        #expect(model.lookupError != nil)
        #expect(!model.canAdd)
        model.title = "Typed Title"
        #expect(model.canAdd)
        model.addToWishlist()
        #expect(model.added?.item.title == "Typed Title")
    }

    @Test func resetReturnsToTheScanner() async throws {
        let model = model(try store(), records: Self.records)
        model.scanned(Self.unknown.isbn13)
        await waitUntil { !model.isSearching }
        model.reset()
        #expect(model.isbn == nil && model.candidates.isEmpty && model.title.isEmpty && model.entry.isEmpty)
    }

    @Test func yearParsing() {
        #expect(ISBNLookupModel.year("2003-05-01") == 2003)
        #expect(ISBNLookupModel.year("1897") == 1897)
        #expect(ISBNLookupModel.year("05/01/2003") == nil)
        #expect(ISBNLookupModel.year(nil) == nil)
    }

    @Test func providerSearchStopsAtTheFirstISBNCarrier() async throws {
        let fetch = MetadataFetchService(
            providers: {
                [MetadataProvider(id: "slow", name: "Slow", isActive: true, isGloballyEnabled: true),
                 MetadataProvider(id: "good", name: "Good", isActive: true, isGloballyEnabled: true),
                 MetadataProvider(id: "off", name: "Off", isActive: false, isGloballyEnabled: true)]
            },
            search: { query, provider in
                #expect(query == Self.unknown.isbn13)
                #expect(provider != "off")
                if provider == "slow" { try await Task.sleep(for: .seconds(30)) }
                return [ProviderRecord(id: provider, providerID: provider, providerName: provider, title: "Found",
                                       identifiers: ["isbn": Self.unknown.isbn13])]
            },
            loadBook: { _, _ in throw CancellationError() },
            save: { _, _, _, _ in SaveReport() },
            replaceCover: { _, _, _ in },
            currentCover: { _ in Data() },
            remoteImage: { _ in Data() }
        )
        let clock = ContinuousClock()
        let start = clock.now
        let records = try await ISBNLookupService.searchProviders(isbn: Self.unknown, fetch: fetch)
        #expect(records.map(\.id) == ["good"])
        #expect(clock.now - start < .seconds(10), "did not wait for the slow provider")
    }
}
