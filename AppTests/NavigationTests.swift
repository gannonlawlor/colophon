import Foundation
import UniformTypeIdentifiers
import Testing
@testable import Colophon

@Suite("navigation")
@MainActor
struct NavigatorTests {
    @Test func destinationsMapToIPhoneTabs() {
        #expect(AppNavigator.tab(for: .library) == .library)
        #expect(AppNavigator.tab(for: .recentlyAdded) == .recentlyAdded)
        #expect(AppNavigator.tab(for: .shelf(4)) == .shelves)
        #expect(AppNavigator.tab(for: .shelves) == .shelves)
        #expect(AppNavigator.tab(for: .wishlist) == .wishlist)
        for destination: AppNavigator.Destination in [.attention, .uploads, .admin, .settings] {
            #expect(AppNavigator.tab(for: destination) == .settings, "\(destination) lives under Settings on iPhone")
        }
    }

    @Test func choosingATabShowsItsRoot() {
        let navigator = AppNavigator()
        navigator.open(.shelf(3))
        navigator.tab = .shelves
        #expect(navigator.destination == .shelf(3), "same tab: unchanged")
        navigator.tab = .wishlist
        #expect(navigator.destination == .wishlist)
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
        navigator.open(.wishlist)
        navigator.openBook(5)
        #expect(navigator.destination == .wishlist && navigator.pendingBook == 5)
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
