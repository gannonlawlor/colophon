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

    @Test func recentlyAddedAndShelvesHaveTabsWhenSwitchedOn() {
        let navigator = AppNavigator()
        #expect(navigator.visibleTabs == [.library, .settings], "off by default")
        navigator.showsRecentlyAddedTab = true
        #expect(navigator.visibleTabs == [.library, .recentlyAdded, .settings])
        #expect(navigator.tab(for: .recentlyAdded) == .recentlyAdded)
        #expect(navigator.tab(for: .shelves) == .library, "Shelves has no tab yet: still on the Library")
        navigator.showsShelvesTab = true
        #expect(navigator.visibleTabs == [.library, .recentlyAdded, .shelves, .settings])
        #expect(navigator.tab(for: .shelves) == .shelves)
        #expect(navigator.tab(for: .shelf(4)) == .shelves, "a shelf opens on the Shelves tab")
        navigator.tab = .shelves
        #expect(navigator.destination == .shelves)
        navigator.open(.shelf(4))
        navigator.tab = .shelves
        #expect(navigator.destination == .shelf(4), "same tab: unchanged")
        navigator.showsShelvesTab = false
        #expect(navigator.tab == .library, "switched off while showing: the shelf is on the Library tab")
    }

    @Test func swipingMovesToTheTabBesideAndStopsAtTheEnds() {
        let navigator = AppNavigator()
        #expect(!navigator.selectAdjacentTab(-1), "Library is the first tab")
        #expect(navigator.selectAdjacentTab(1))
        #expect(navigator.tab == .settings, "optional tabs off: Settings is next to the Library")
        #expect(navigator.tabRequestID == navigator.requestID, "like choosing it in the tab bar")
        #expect(!navigator.selectAdjacentTab(1), "Settings is the last tab")
        navigator.showsRecentlyAddedTab = true
        navigator.showsShelvesTab = true
        #expect(navigator.selectAdjacentTab(-1))
        #expect(navigator.tab == .shelves)
        #expect(navigator.selectAdjacentTab(-1))
        #expect(navigator.tab == .recentlyAdded && navigator.destination == .recentlyAdded)
        navigator.open(.wishlist)
        #expect(navigator.selectAdjacentTab(-1))
        #expect(navigator.tab == .shelves, "from a place under Settings: the tab before Settings")
    }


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
        #expect(navigator.destination == .recentlyAdded && navigator.pendingBook == 4, "over Recently Added, on whichever tab shows it")
        navigator.open(.shelf(3))
        navigator.openBook(9)
        #expect(navigator.destination == .shelf(3) && navigator.pendingBook == 9)
        navigator.open(.settings)
        navigator.openBook(6)
        #expect(navigator.destination == .library && navigator.pendingBook == 6)
        navigator.open(.attention)
        navigator.openBook(7)
        #expect(navigator.destination == .library, "tabs: not over a place pushed under Settings")
        navigator.usesTabs = false
        navigator.open(.attention)
        navigator.openBook(8)
        #expect(navigator.destination == .attention, "sidebar: over the place")
    }

    @Test func retiredShelfmarkPreferencesAreRemoved() throws {
        let suite = "retired-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "shelfmark.showsFindBookTab")
        defaults.set(Data([1]), forKey: "shelfmark.importWatch")
        defaults.set("list", forKey: "browsing.layout")
        RetiredData.removePreferences(from: defaults)
        #expect(defaults.object(forKey: "shelfmark.showsFindBookTab") == nil)
        #expect(defaults.object(forKey: "shelfmark.importWatch") == nil)
        #expect(defaults.string(forKey: "browsing.layout") == "list", "other preferences stay")
    }

    @Test func dragItemRoundTrips() throws {
        let item = BookDragItem(id: 32, title: "The war of the worlds")
        let data = try JSONEncoder().encode(item)
        #expect(try JSONDecoder().decode(BookDragItem.self, from: data) == item)
        #expect(UTType.colophonBook.identifier == "com.jackabee.colophon.book")
    }
}
