import Foundation
import UniformTypeIdentifiers
import Testing
@testable import Colophon

@Suite("navigation")
@MainActor
struct NavigatorTests {
    @Test func destinationsMapToIPhoneTabs() {
        let navigator = AppNavigator()
        for destination: AppNavigator.Destination in [.library, .recentlyAdded, .shelves, .shelf(4)] {
            #expect(navigator.tab(for: destination) == .library, "\(destination) is on the Library tab on iPhone")
        }
        for destination: AppNavigator.Destination in [.attention, .wishlist, .uploads, .admin, .settings] {
            #expect(navigator.tab(for: destination) == .settings, "\(destination) lives under Settings on iPhone")
        }
    }

    #if SHELFMARK
    @Test func findBookHasATabOnlyWhenTheTabBarShowsOne() {
        let navigator = AppNavigator()
        #expect(navigator.tab(for: .shelfmark) == .settings, "no tab: pushed under Settings")
        var shows = true
        navigator.hasFindBookTab = { shows }
        #expect(navigator.tab(for: .shelfmark) == .findBook)
        navigator.tab = .findBook
        #expect(navigator.destination == .shelfmark)
        shows = false
        #expect(navigator.tab == .settings, "switched off while showing: falls back to Settings")
    }
    #endif

    @Test func choosingATabShowsItsRoot() {
        let navigator = AppNavigator()
        navigator.open(.shelf(3))
        navigator.tab = .library
        #expect(navigator.destination == .shelf(3), "same tab: unchanged")
        navigator.tab = .settings
        #expect(navigator.destination == .settings)
        navigator.open(.wishlist)
        navigator.tab = .settings
        #expect(navigator.destination == .wishlist, "the Wishlist is under Settings: unchanged")
        navigator.tab = .library
        #expect(navigator.destination == .library)
        #expect(navigator.tabRequestID == navigator.requestID, "a tab choice: the stack keeps what it shows")
        navigator.open(.library)
        #expect(navigator.tabRequestID != navigator.requestID, "an explicit request pops to the root")
    }

    @Test func everyOpenIsANewRequest() {
        let navigator = AppNavigator()
        let first = navigator.requestID
        navigator.open(.library)
        #expect(navigator.requestID > first, "re-selecting pops to the root")
        navigator.open(.wishlist, book: 7)
        #expect(navigator.pendingBook == 7)
    }

    @Test func aBookOpensOverAUsefulPlace() {
        let navigator = AppNavigator()
        navigator.openBook(5)
        #expect(navigator.destination == .library && navigator.pendingBook == 5)
        navigator.open(.recentlyAdded)
        navigator.openBook(4)
        #expect(navigator.destination == .library, "tabs: Recently Added is pushed on the Library, which pops it")
        navigator.open(.settings)
        navigator.openBook(6)
        #expect(navigator.destination == .library && navigator.pendingBook == 6)
        navigator.open(.attention)
        navigator.openBook(7)
        #expect(navigator.destination == .library, "tabs: not over a pushed place")
        navigator.usesTabs = false
        navigator.open(.attention)
        navigator.openBook(8)
        #expect(navigator.destination == .attention, "sidebar: over the place")
    }

    @Test func dragItemRoundTrips() throws {
        let item = BookDragItem(id: 32, title: "The war of the worlds")
        let data = try JSONEncoder().encode(item)
        #expect(try JSONDecoder().decode(BookDragItem.self, from: data) == item)
        #expect(UTType.colophonBook.identifier == "com.jackabee.colophon.book")
    }
}
