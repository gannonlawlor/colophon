import Foundation
import GRDB
import Testing
@testable import LibraryStore

@Suite("ISBN")
struct ISBNTests {
    @Test(arguments: [
        ("9780141439846", "9780141439846"),
        ("978-0-14-143984-6", "9780141439846"),
        ("ISBN 978 0 14 143984 6", "9780141439846"),
        ("isbn-13: 9780141439846", "9780141439846"),
        ("014143984X", "9780141439846"),
        ("0-14-143984-x", "9780141439846"),
        ("080442957X", "9780804429573"),
        ("080442957x", "9780804429573"),
        ("9791032305690", "9791032305690"),
    ])
    func validFormsNormaliseToISBN13(input: String, expected: String) throws {
        #expect(try ISBN(input).isbn13 == expected)
    }

    @Test func isbn10FormOnlyFor978() throws {
        #expect(try ISBN("9780804429573").isbn10 == "080442957X")
        #expect(try ISBN("9780141439846").isbn10 == "014143984X")
        #expect(try ISBN("9791032305690").isbn10 == nil)
        #expect(try ISBN("014143984X").forms == ["9780141439846", "014143984X"])
        #expect(try ISBN("9780141439846").display == "978-0141439846")
    }

    @Test(arguments: [
        ("", ISBN.Problem.empty),
        ("  - ", .empty),
        ("9780141439847", .badChecksum),
        ("0141439846", .badChecksum),
        ("978014143984", .wrongLength(12)),
        ("97801414398466", .wrongLength(14)),
        ("97801414398X6", .invalidCharacters),
        ("X141439846", .invalidCharacters),
        ("abc", .invalidCharacters),
        ("4006381333931", .notABook), // a valid EAN-13 for a pen
    ])
    func problemsAreNamed(input: String, problem: ISBN.Problem) {
        #expect(throws: problem) { try ISBN(input) }
        #expect(ISBN.parse(input) == nil)
    }
}

@Suite("store: wishlist")
struct WishlistStoreTests {
    let store: LibraryStore
    static let dracula = try! ISBN("9780141439846")
    static let unknown = try! ISBN("9780000000002")

    init() throws {
        store = try Sample.store()
    }

    func input(_ isbn: ISBN?, _ title: String, _ authors: String = "") -> WishlistInput {
        WishlistInput(isbn: isbn, title: title, authors: authors, publisher: "Penguin", year: 2003)
    }

    @Test func addListsAndRefusesDuplicates() throws {
        let first = try store.addToWishlist(input(Self.unknown, "  Unwritten Book ", "Nobody"), now: Sample.day(0))
        guard case .added(let item) = first else { Issue.record("not added"); return }
        #expect(item.title == "Unwritten Book")
        #expect(!item.isAcquired)
        let again = try store.addToWishlist(input(Self.unknown, "Another Title"))
        #expect(again == .alreadyListed(item))
        #expect(try store.wishlistItems().count == 1)
        #expect(throws: WishlistError.missingTitle) { try store.addToWishlist(input(nil, "  ")) }
        // Items without an ISBN are not deduplicated by it.
        try store.addToWishlist(input(nil, "Typed In"))
        try store.addToWishlist(input(nil, "Typed In Too"))
        #expect(try store.wishlistItems().count == 3)
    }

    @Test func searchCoversTextAndEitherISBNForm() throws {
        try store.addToWishlist(input(Self.unknown, "Unwritten Book", "Nobody"))
        try store.addToWishlist(WishlistInput(isbn: nil, title: "Other", authors: "Someone", note: "birthday 50%"))
        #expect(try store.wishlistItems(search: "unwritten").map(\.title) == ["Unwritten Book"])
        #expect(try store.wishlistItems(search: "NOBODY").count == 1)
        #expect(try store.wishlistItems(search: "0000000002").count == 1, "ISBN substring")
        #expect(try store.wishlistItems(search: "50%").map(\.title) == ["Other"], "% is literal")
        #expect(try store.wishlistItems(search: "_").isEmpty, "_ is literal")
        #expect(try store.wishlistItems(search: "zzz").isEmpty)
    }

    @Test func matchesLibraryByISBNIdentifierInEitherForm() throws {
        try store.setIdentifiers([(type: "isbn", value: "0-14-143984-x")], bookID: 10)
        #expect(try store.libraryBooks(isbn: Self.dracula) == [10])
        #expect(try store.libraryBooks(isbn: Self.unknown).isEmpty)
    }

    @Test func matchesLibraryByLooseTitleAndSurname() throws {
        #expect(try store.libraryBooks(title: "Hound of the Baskervilles: Another Adventure", authors: "Sir Arthur Conan Doyle") == [10])
        #expect(try store.libraryBooks(title: "the WAR of the worlds", authors: "Wells, H. G.") == [32])
        #expect(try store.libraryBooks(title: "Emma", authors: "") == [3])
        #expect(try store.libraryBooks(title: "Emma", authors: "Someone Else").isEmpty, "author must overlap")
        #expect(try store.libraryBooks(title: "Emmanuelle", authors: "").isEmpty, "whole title, not a prefix")
        #expect(try store.libraryBooks(title: "Don Quijote", authors: "Miguel de Cervantes Saavedra") == [21])
        #expect(try store.libraryBooks(title: "Moby Dick; Or, The Whale", authors: "Herman Melville") == [20], "archived counts")
        #expect(try store.libraryBooks(title: "Moby Dick", authors: "Herman Melville") == [20], "a subtitle after a semicolon is ignored")
    }

    @Test func surnamesHandleCommaNamesAndSuffixes() {
        #expect(TitleKey.surnames("Du Bois, W. E. B.") == ["bois"])
        #expect(TitleKey.surnames("W. E. B. Du Bois") == ["bois"])
        #expect(TitleKey.surnames("Martin Luther King, Jr.") == ["king"])
        #expect(TitleKey.surnames("Martin Luther King Jr.") == ["king"])
        #expect(TitleKey.surnames("King, Martin Luther, Jr.") == ["king"])
        #expect(TitleKey.surnames("Martin Luther King, Jr. & Mark Twain") == ["king", "twain"])
        #expect(TitleKey.surnames("Austen, Jane") == ["austen"])
        #expect(TitleKey.surnames("Voltaire") == ["voltaire"])
    }

    @Test func addingABookTheLibraryHasMarksItAcquired() throws {
        let result = try store.addToWishlist(input(nil, "A Study in Scarlet", "Arthur Conan Doyle"), now: Sample.day(9))
        #expect(result.item.acquiredBookID == 6)
        #expect(result.item.acquiredAt == Sample.day(9))
    }

    @Test func anISBNWishIsNotFulfilledByAnOlderSameTitleBook() throws {
        // The user saw "possibly in your library" and still wants this edition.
        let item = try store.addToWishlist(input(Self.unknown, "A Study in Scarlet", "Arthur Conan Doyle"), now: Sample.day(9)).item
        #expect(!item.isAcquired)
        #expect(try store.updateWishlistAcquisitions(now: Sample.day(10)).isEmpty)
        // The library's ISBN for it does count.
        try store.setIdentifiers([(type: "isbn", value: Self.unknown.isbn13)], bookID: 6)
        #expect(try store.updateWishlistAcquisitions(now: Sample.day(11)).first?.acquiredBookID == 6)
    }

    @Test func syncMarksItemsAcquiredWhenTheirBookArrives() throws {
        let item = try store.addToWishlist(input(Self.unknown, "Brand New Novel", "New Author"), now: Sample.day(5)).item
        #expect(try store.updateWishlistAcquisitions().isEmpty)
        try store.upsertBooks([BookInput(id: 99, uuid: "u99", title: "Brand New Novel", titleSort: "Brand New Novel",
                                         authors: ["New Author"], authorSort: "Author, New", dateAdded: Sample.day(10))])
        let marked = try store.updateWishlistAcquisitions(now: Sample.day(11))
        #expect(marked.map(\.id) == [item.id])
        #expect(marked.first?.acquiredBookID == 99)
        #expect(try store.updateWishlistAcquisitions().isEmpty, "already acquired")
        // Wanted items sort before acquired ones.
        try store.addToWishlist(input(nil, "Still Wanted"))
        #expect(try store.wishlistItems().map(\.title) == ["Still Wanted", "Brand New Novel"])
    }

    @Test func deleteAndNote() throws {
        let a = try store.addToWishlist(input(nil, "One")).item
        let b = try store.addToWishlist(input(nil, "Two")).item
        try store.updateWishlistNote(id: a.id, note: "  for Mum ")
        #expect(try store.wishlistItems().first { $0.id == a.id }?.note == "for Mum")
        try store.updateWishlistNote(id: a.id, note: " ")
        #expect(try store.wishlistItems().first { $0.id == a.id }?.note == nil)
        try store.deleteWishlistItems(ids: [b.id])
        #expect(try store.wishlistItems().map(\.title) == ["One"])
    }

    @Test func signOutKeepsTheWishlistButDropsBookLinks() throws {
        try store.addToWishlist(input(nil, "Emma", "Jane Austen"), now: Sample.day(1))
        try store.addToWishlist(input(Self.unknown, "Wanted", "Someone"), now: Sample.day(2))
        try store.eraseAll()
        let items = try store.wishlistItems()
        #expect(try store.totalBookCount() == 0)
        #expect(items.map(\.title) == ["Wanted", "Emma"])
        #expect(items[1].isAcquired && items[1].acquiredBookID == nil)
        #expect(items[0].isbn == Self.unknown)
        try store.eraseAll(keepingWishlist: false)
        #expect(try store.wishlistItems().isEmpty)
    }

    @Test func shareTextListsWantedThenAcquired() {
        let items = [
            WishlistItem(id: 1, isbn: Self.unknown, title: "Wanted", authors: "Someone", year: 2020, note: "hardback", addedAt: Sample.day(0)),
            WishlistItem(id: 2, isbn: nil, title: "Got It", authors: "", addedAt: Sample.day(0), acquiredAt: Sample.day(1)),
        ]
        #expect(WishlistItem.shareText(items) == """
            My wishlist
            • Wanted by Someone (2020, ISBN 9780000000002): hardback

            Already have
            • Got It
            """)
        #expect(WishlistItem.shareText([]) == "")
    }

    @Test func migrationFromV3AddsTheTable() throws {
        let queue = try DatabaseQueue()
        var migrator = Schema.migrator
        try migrator.migrate(queue, upTo: "v3")
        #expect(try queue.read { try $0.tableExists("wishlistItem") } == false)
        migrator = Schema.migrator
        try migrator.migrate(queue)
        #expect(try queue.read { try $0.tableExists("wishlistItem") })
    }
}
