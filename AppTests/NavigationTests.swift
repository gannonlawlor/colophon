import CWAClient
import Foundation
import LibraryStore
import LibrarySync
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Testing
@testable import Colophon

@Suite("navigation")
@MainActor
struct NavigatorTests {
    @Test func destinationsMapToIPhoneTabs() {
        #expect(AppNavigator().destination == .home, "the app opens on Home")
        for destination: AppNavigator.Destination in [.home, .recentlyAdded, .shelves, .shelf(4)] {
            #expect(AppNavigator.tab(for: destination) == .home, "\(destination) is reached from Home on iPhone")
        }
        #expect(AppNavigator.tab(for: .library) == .library)
        #expect(AppNavigator.tab(for: .search) == .search)
        for destination: AppNavigator.Destination in [.attention, .wishlist, .uploads, .admin, .settings] {
            #expect(AppNavigator.tab(for: destination) == .settings, "\(destination) lives under Settings on iPhone")
        }
        #expect(AppNavigator.Tab.allCases == [.home, .library, .search, .settings], "tab bar order")
    }

    @Test func tabStackRoutesEveryDestinationThroughNavigationPath() {
        let shelf = ShelfSummary(id: 4, serverID: 4, kind: .regular, name: "Read Next", isPublic: false, icon: nil, bookCount: 3)
        #expect(TabStackRoutes.routes(for: .home, on: .home, shelf: { _ in nil }) == [])
        #expect(TabStackRoutes.routes(for: .recentlyAdded, on: .home, shelf: { _ in nil }) == [.recentlyAdded])
        #expect(TabStackRoutes.routes(for: .shelves, on: .home, shelf: { _ in nil }) == [.shelves])
        #expect(TabStackRoutes.routes(for: .shelf(4), on: .home, shelf: { $0 == 4 ? shelf : nil }) == [.shelf(shelf)])
        #expect(TabStackRoutes.routes(for: .shelf(99), on: .home, shelf: { _ in nil }) == [.shelves])
        #expect(TabStackRoutes.routes(for: .library, on: .library, shelf: { _ in nil }) == [])
        #expect(TabStackRoutes.routes(for: .search, on: .search, shelf: { _ in nil }) == [])
        #expect(TabStackRoutes.routes(for: .settings, on: .settings, shelf: { _ in nil }) == [])
        #expect(TabStackRoutes.routes(for: .attention, on: .settings, shelf: { _ in nil }) == [.attention])
        #expect(TabStackRoutes.routes(for: .wishlist, on: .settings, shelf: { _ in nil }) == [.wishlist])
        #expect(TabStackRoutes.routes(for: .uploads, on: .settings, shelf: { _ in nil }) == [.uploads])
        #expect(TabStackRoutes.routes(for: .admin, on: .settings, shelf: { _ in nil }) == [.admin])
        #expect(TabStackRoutes.routes(for: .attention, on: .home, shelf: { _ in nil }) == nil)
        #expect(TabStackRoutes.routes(for: .recentlyAdded, on: .settings, shelf: { _ in nil }) == nil)
    }

    @Test func swipingMovesToTheTabBesideAndStopsAtTheEnds() {
        let navigator = AppNavigator()
        #expect(!navigator.canSelectAdjacentTab(-1) && navigator.canSelectAdjacentTab(1))
        #expect(!navigator.selectAdjacentTab(-1), "Home is the first tab")
        #expect(navigator.selectAdjacentTab(1))
        #expect(navigator.tab == .library && navigator.destination == .library)
        #expect(navigator.tabRequestID == navigator.requestID, "like choosing it in the tab bar")
        #expect(navigator.selectAdjacentTab(1))
        #expect(navigator.tab == .search)
        #expect(navigator.selectAdjacentTab(1))
        #expect(navigator.tab == .settings)
        #expect(!navigator.canSelectAdjacentTab(1))
        #expect(!navigator.selectAdjacentTab(1), "Settings is the last tab")
        navigator.open(.wishlist)
        #expect(navigator.selectAdjacentTab(-1))
        #expect(navigator.tab == .search, "from a place under Settings: the tab before Settings")
        navigator.open(.shelf(4))
        #expect(navigator.selectAdjacentTab(1))
        #expect(navigator.tab == .library, "from a shelf pushed on Home: the tab after Home")
    }

    @Test func searchOnlyAutoFocusesOnExplicitNavigationNotTabSwitches() {
        let navigator = AppNavigator()
        navigator.tab = .library
        #expect(navigator.selectAdjacentTab(1))
        #expect(navigator.tab == .search && navigator.searchActivations == 0, "swiped past: no keyboard")
        navigator.tab = .settings
        navigator.tab = .search
        #expect(navigator.searchActivations == 0, "tab bar tap does not pop the keyboard")
        navigator.tab = .search
        #expect(navigator.searchActivations == 0, "already there: unchanged")
        navigator.open(.search)
        #expect(navigator.searchActivations == 1, "an explicit link or command focuses Search")
        navigator.open(.search, book: 3)
        #expect(navigator.searchActivations == 1, "a book opening over Search does not raise the keyboard")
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
            SwiftUI.Tab("First", systemImage: "1.circle") {
                NavigationStack {
                    Color.red
                        .navigationTitle("First")
                        .toolbarTitleDisplayMode(.inlineLarge)
                }
            }
            SwiftUI.Tab("Second", systemImage: "2.circle") {
                NavigationStack {
                    Color.blue
                        .navigationTitle("Second")
                        .toolbarTitleDisplayMode(.inlineLarge)
                }
            }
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

        func findNavBar(in view: UIView) -> UINavigationBar? {
            if let bar = view as? UINavigationBar { return bar }
            for sub in view.subviews {
                if let found = findNavBar(in: sub) { return found }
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
        let container = try #require(current.view.superview, "current tab sits inside the tab bar controller container")
        let currentBar = try #require(findNavBar(in: current.view))
        next.view.frame = container.bounds
        container.insertSubview(next.view, aboveSubview: current.view)
        next.beginAppearanceTransition(true, animated: false)
        next.view.setNeedsLayout()
        next.view.layoutIfNeeded()
        #expect(next.view.safeAreaInsets == current.view.safeAreaInsets, "staged unvisited tab gets full safe area")
        let nextBar = try #require(findNavBar(in: next.view))
        #expect(abs(nextBar.frame.minY - currentBar.frame.minY) < 1, "staged tab header aligns below the status bar")
        next.beginAppearanceTransition(false, animated: false)
        next.endAppearanceTransition()
        next.view.removeFromSuperview()

        let pill = try #require(TabBarPillTracker.make(for: tabs), "discovers the floating tab bar selection pill")
        #expect(pill.currentIndex == 0)
        #expect(pill.slotFrames.count == 2)
        let step = pill.slotFrames[1].minX - pill.slotFrames[0].minX
        #expect(step > 20)
        pill.setProgress(0.5, offset: 1)
        #expect(abs((pill.pillView?.transform.tx ?? 0) - step * 0.5) < 0.01)
        pill.setProgress(1.0, offset: 1)
        #expect(abs((pill.pillView?.transform.tx ?? 0) - step) < 0.01)
        pill.resetTransform()
        #expect(pill.pillView?.transform == .identity)
    }

    @Test func rootTabHeaderScrollPolicyUsesHysteresisWithoutOscillation() {
        let standard = TabHeaderScrollPolicy.standard
        // Below threshold stays visible.
        #expect(!standard.nextHiddenState(isHidden: false, scrolledFromTop: 0, isPinnedVisible: false))
        #expect(!standard.nextHiddenState(isHidden: false, scrolledFromTop: 24, isPinnedVisible: false))
        // Past hide threshold hides the header chrome.
        #expect(standard.nextHiddenState(isHidden: false, scrolledFromTop: 25, isPinnedVisible: false))
        // Stays hidden until back near the top.
        #expect(standard.nextHiddenState(isHidden: true, scrolledFromTop: 10, isPinnedVisible: false))
        // Scrolling back to the top shows the header again.
        #expect(!standard.nextHiddenState(isHidden: true, scrolledFromTop: 2, isPinnedVisible: false))
        // Pinned visible (e.g. active search or selection) always shows the header.
        #expect(!standard.nextHiddenState(isHidden: true, scrolledFromTop: 400, isPinnedVisible: true))

        // Search tab collapses its search drawer (~52 pt): hysteresis prevents oscillation.
        let search = TabHeaderScrollPolicy.withSearchBar
        #expect(!search.nextHiddenState(isHidden: false, scrolledFromTop: 68, isPinnedVisible: false))
        #expect(search.nextHiddenState(isHidden: false, scrolledFromTop: 69, isPinnedVisible: false))
        #expect(search.nextHiddenState(isHidden: true, scrolledFromTop: 15, isPinnedVisible: false))
        #expect(!search.nextHiddenState(isHidden: true, scrolledFromTop: 0, isPinnedVisible: false))
    }

    @Test func pillTranslationAndEdgeRubberBandMath() {
        #expect(TabSwipePhysics.pillTranslation(progress: 0, fromSlotX: 4, toSlotX: 90) == 0)
        #expect(TabSwipePhysics.pillTranslation(progress: 0.5, fromSlotX: 4, toSlotX: 90) == 43)
        #expect(TabSwipePhysics.pillTranslation(progress: 1, fromSlotX: 4, toSlotX: 90) == 86)
        #expect(TabSwipePhysics.pillTranslation(progress: 1.5, fromSlotX: 4, toSlotX: 90) == 86)
        #expect(TabSwipePhysics.pillTranslation(progress: 0.5, fromSlotX: 90, toSlotX: 4) == -43)
        // Dragging right on the first tab (resistedOffset > 0) nudges the pill slightly left.
        let leftNudge = TabSwipePhysics.pillEdgeRubberBand(resistedOffset: 40, containerWidth: 400, slotStep: 86)
        #expect(leftNudge < 0 && leftNudge > -10)
    }


    @Test func choosingATabShowsItsRoot() {
        let navigator = AppNavigator()
        navigator.open(.shelf(3))
        navigator.tab = .home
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
        #expect(navigator.destination == .home && navigator.pendingBook == 5, "over Home, where the app opens")
        navigator.open(.search)
        navigator.openBook(2)
        #expect(navigator.destination == .search && navigator.pendingBook == 2)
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

    @Test func retiredOptionalTabPreferencesAreRemoved() throws {
        let suite = "retired-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "tabs.recentlyAdded")
        defaults.set(true, forKey: "tabs.shelves")
        RetiredData.removePreferences(from: defaults)
        #expect(defaults.object(forKey: "tabs.recentlyAdded") == nil)
        #expect(defaults.object(forKey: "tabs.shelves") == nil)
    }

    @Test func homeDayNumberChangesAtLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 6)))
        let evening = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 23)))
        let next = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0, minute: 1)))
        #expect(HomeView.dayNumber(morning, calendar: calendar) == HomeView.dayNumber(evening, calendar: calendar))
        #expect(HomeView.dayNumber(next, calendar: calendar) == HomeView.dayNumber(morning, calendar: calendar) + 1)
    }

    @Test func dragItemRoundTrips() throws {
        let item = BookDragItem(id: 32, title: "The war of the worlds")
        let data = try JSONEncoder().encode(item)
        #expect(try JSONDecoder().decode(BookDragItem.self, from: data) == item)
        #expect(UTType.colophonBook.identifier == "com.jackabee.colophon.book")
    }

    @Test func browseRoutePusherPreservesIdentityEqualityAcrossPushes() {
        let stack = BrowseRouteStack()
        let other = BrowseRouteStack()
        let first = BrowseRoutePusher(stack)
        let second = BrowseRoutePusher(stack)
        #expect(first == second)
        #expect(first != BrowseRoutePusher(other))
        first(.attention)
        #expect(stack.path.count == 1)
        #expect(BrowseRoutePusher(stack) == first, "appending routes must not change environment equality")

        let selectionA = BookSelection()
        let selectionB = BookSelection()
        #expect(SelectionStarter(selectionA) == SelectionStarter(selectionA))
        #expect(SelectionStarter(selectionA) != SelectionStarter(selectionB))

        let scrollA = EditorScrollTarget()
        let scrollB = EditorScrollTarget()
        #expect(EditorScroller(scrollA) == EditorScroller(scrollA))
        #expect(EditorScroller(scrollA) != EditorScroller(scrollB))
    }

    @Test func swipingThroughAllTabsToSettingsStaysResponsiveOnline() async throws {
        let transport = FakeServerTransport()
        let store = try LibraryStore.inMemory()
        try store.addSyntheticBooks(count: 30)
        try store.setSyncDate(Date(), for: SyncStateKey.lastFullSync)
        let account = StoredAccount(serverURL: "http://cwa.test", username: "admin", password: "secret", customHeaders: [])
        let dependencies = AppDependencies(
            accountStore: InMemoryAccountStore(account),
            libraryStore: store,
            rateLimiter: LoginRateLimiter(limits: .init(perMinute: 10, perDay: 10)),
            transport: transport
        )
        let app = AppModel(dependencies: dependencies)
        await app.start(resetFirst: false)

        let host = UIHostingController(rootView: MainTabView().environment(app))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = if let scene { UIWindow(windowScene: scene) } else { UIWindow() }
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        func findTabBarController(in vc: UIViewController) -> UITabBarController? {
            if let tabs = vc as? UITabBarController { return tabs }
            for child in vc.children {
                if let found = findTabBarController(in: child) { return found }
            }
            return nil
        }

        func findNavigationController(in vc: UIViewController) -> UINavigationController? {
            if let nav = vc as? UINavigationController { return nav }
            for child in vc.children {
                if let found = findNavigationController(in: child) { return found }
            }
            return nil
        }

        let tabs = try #require(findTabBarController(in: host))
        // Walk Home -> Library -> Search -> Settings the same way TabSwipeInstaller commits a swipe.
        for _ in 0..<3 {
            let current = try #require(tabs.selectedTab?.viewController ?? tabs.selectedViewController)
            let container = try #require(current.view.superview)
            let targetTab = TabSwipePhysics.adjacentTab(in: tabs, offset: 1)
            let targetVC = try #require(targetTab?.viewController ?? TabSwipePhysics.adjacentTabController(in: tabs, offset: 1))
            targetVC.loadViewIfNeeded()
            let targetView = try #require(targetVC.view)
            UIView.performWithoutAnimation {
                targetView.frame = container.bounds
                container.insertSubview(targetView, aboveSubview: current.view)
                targetVC.beginAppearanceTransition(true, animated: false)
                targetView.setNeedsLayout()
                targetView.layoutIfNeeded()
            }
            try await Task.sleep(for: .milliseconds(80))
            UIView.performWithoutAnimation {
                targetVC.endAppearanceTransition()
                targetView.removeFromSuperview()
                app.navigator.selectAdjacentTab(1)
                TabSwipePhysics.selectTab(targetTab, controller: targetVC, in: tabs)
                tabs.tabBar.layoutIfNeeded()
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        #expect(app.navigator.tab == .settings)

        // Scroll Settings down past the header hide threshold and verify the navigation bar stays
        // mounted (never collapsing adjustedContentInset.top) and the main thread stays idle.
        func findScrollViews(in view: UIView) -> [UIScrollView] {
            var found: [UIScrollView] = []
            if let sv = view as? UIScrollView { found.append(sv) }
            for sub in view.subviews { found.append(contentsOf: findScrollViews(in: sub)) }
            return found
        }
        let settingsVC = try #require(tabs.selectedTab?.viewController ?? tabs.selectedViewController)
        let settingsNav = try #require(findNavigationController(in: settingsVC))
        let sv = try #require(findScrollViews(in: settingsVC.view).first)
        let initialTopInset = sv.adjustedContentInset.top
        #expect(!settingsNav.isNavigationBarHidden, "Settings navigation bar starts visible")
        for delta in [CGFloat(28), CGFloat(60), CGFloat(120), CGFloat(0)] {
            sv.setContentOffset(CGPoint(x: 0, y: -initialTopInset + delta), animated: false)
            try await Task.sleep(for: .milliseconds(150))
            #expect(!settingsNav.isNavigationBarHidden,
                    "Settings navigation bar must stay mounted at scroll delta \(delta)")
            #expect(abs(sv.adjustedContentInset.top - initialTopInset) < 1,
                    "Settings top inset must not collapse at scroll delta \(delta) (was \(initialTopInset), now \(sv.adjustedContentInset.top))")
        }

        let clock = ContinuousClock()
        var maxTickGap: Duration = .zero
        for _ in 0..<10 {
            let t0 = clock.now
            try await Task.sleep(for: .milliseconds(50))
            let elapsed = clock.now - t0
            if elapsed > maxTickGap { maxTickGap = elapsed }
        }
        #expect(maxTickGap < .milliseconds(500), "Settings tab must not stall the main thread (max tick gap: \(maxTickGap))")
    }

    @Test func scrolledFormAndListKeepNavigationBarMountedWithoutOscillating() async throws {
        struct ProbeScreen: View {
            let useForm: Bool
            @State private var headerHidden = false

            var body: some View {
                NavigationStack {
                    Group {
                        if useForm {
                            Form {
                                ForEach(0..<30, id: \.self) { index in
                                    Text("Row \(index)")
                                }
                            }
                        } else {
                            List(0..<30, id: \.self) { index in
                                Text("Row \(index)")
                            }
                        }
                    }
                    .trackRootTabHeaderScroll(isHidden: $headerHidden, enabled: true)
                    .rootTabHeaderStyle(title: useForm ? "Settings" : "Library", isHidden: headerHidden, enabled: true)
                }
            }
        }

        func findNavigationController(in vc: UIViewController) -> UINavigationController? {
            if let nav = vc as? UINavigationController { return nav }
            for child in vc.children {
                if let found = findNavigationController(in: child) { return found }
            }
            return nil
        }

        func findScrollView(in view: UIView) -> UIScrollView? {
            if let sv = view as? UIScrollView { return sv }
            for sub in view.subviews {
                if let found = findScrollView(in: sub) { return found }
            }
            return nil
        }

        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        for useForm in [true, false] {
            let label = useForm ? "Form" : "List"
            let host = UIHostingController(rootView: ProbeScreen(useForm: useForm))
            let window = if let scene { UIWindow(windowScene: scene) } else { UIWindow() }
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(150))

            let nav = try #require(findNavigationController(in: host))
            let sv = try #require(findScrollView(in: host.view))
            let initialTopInset = sv.adjustedContentInset.top
            #expect(!nav.isNavigationBarHidden, "\(label) nav bar starts mounted")

            for delta in [CGFloat(28), CGFloat(60), CGFloat(200), CGFloat(0)] {
                sv.setContentOffset(CGPoint(x: 0, y: -initialTopInset + delta), animated: false)
                try await Task.sleep(for: .milliseconds(150))
                #expect(!nav.isNavigationBarHidden,
                        "\(label) nav bar must remain mounted at scroll delta \(delta)")
                #expect(abs(sv.adjustedContentInset.top - initialTopInset) < 1,
                        "\(label) top inset must remain stable at scroll delta \(delta)")
            }
        }
    }
}
