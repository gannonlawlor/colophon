import Foundation
import SwiftUI
import UIKit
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

    @Test func interactiveTabSwipePhysics() {
        let width: CGFloat = 400
        // Dragging past 28% commits even with zero release velocity.
        #expect(TabSwipePhysics.shouldCommit(translation: -120, velocity: 0, width: width, offset: 1))
        #expect(TabSwipePhysics.shouldCommit(translation: 120, velocity: 0, width: width, offset: -1))
        // Short slow drag cancels back to the current tab.
        #expect(!TabSwipePhysics.shouldCommit(translation: -60, velocity: -50, width: width, offset: 1))
        // Quick flick commits even over a short distance.
        #expect(TabSwipePhysics.shouldCommit(translation: -24, velocity: -650, width: width, offset: 1))
        #expect(TabSwipePhysics.shouldCommit(translation: 24, velocity: 650, width: width, offset: -1))
        // Dragging far but flicking back cancels.
        #expect(!TabSwipePhysics.shouldCommit(translation: -180, velocity: 350, width: width, offset: 1))
        // Rubber-band resists monotonically and stays bounded under 20% of width.
        let small = TabSwipePhysics.rubberBand(offset: 40, width: width)
        let large = TabSwipePhysics.rubberBand(offset: 400, width: width)
        #expect(small > 0 && small < large && large < width * 0.20)
        #expect(TabSwipePhysics.rubberBand(offset: -40, width: width) == -small)
        // Spring velocity stays clamped to a safe range.
        #expect(TabSwipePhysics.initialSpringVelocity(gestureVelocity: 10_000, remainingDistance: 20) == 12)
        #expect(TabSwipePhysics.initialSpringVelocity(gestureVelocity: 0, remainingDistance: 100) == 0)
    }

    @Test func swiftUITabViewExposesAdjacentTabControllerForInteractiveStaging() async throws {
        let host = UIHostingController(rootView: TabView {
            SwiftUI.Tab("First", systemImage: "1.circle") { Color.red }
            SwiftUI.Tab("Second", systemImage: "2.circle") { Color.blue }
        })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        func findTabBarController(in vc: UIViewController) -> UITabBarController? {
            if let tabs = vc as? UITabBarController { return tabs }
            for child in vc.children {
                if let found = findTabBarController(in: child) { return found }
            }
            return nil
        }

        let tabs = try #require(findTabBarController(in: host), "SwiftUI TabView hosts a UITabBarController")
        #expect(TabSwipePhysics.adjacentTabController(in: tabs, offset: -1) == nil, "no tab before first")
        let next = try #require(TabSwipePhysics.adjacentTabController(in: tabs, offset: 1), "second tab is stageable")
        next.loadViewIfNeeded()
        #expect(next.view != nil)
        let current = try #require(tabs.selectedTab?.viewController ?? tabs.selectedViewController)
        #expect(current !== next)
        #expect(current.view.superview != nil, "current tab sits inside the tab bar controller container")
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
