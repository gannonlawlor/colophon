import LibraryStore
import SwiftUI
import UIKit

/// A tab's navigation stack on iPhone. What the navigator asks of the tab (a place from a
/// Home section, a link, the widget; a book on top) goes through the same path as the links
/// inside it: a place pushed any other way ends up above what is opened from it.
struct TabStack<Root: View>: View {
    let tab: AppNavigator.Tab
    @ViewBuilder var root: () -> Root

    @Environment(AppModel.self) private var app
    @State private var navigation = BrowseRouteStack()
    /// The navigator request this stack last acted on.
    @State private var handledRequest: Int?

    var body: some View {
        @Bindable var navigation = navigation
        NavigationStack(path: $navigation.path) {
            root().browseDestinations()
        }
        .environment(\.pushBrowseRoute, BrowseRoutePusher(navigation))
        .onChange(of: app.navigator.requestID, initial: true) { follow(app.navigator) }
    }

    private func follow(_ navigator: AppNavigator) {
        // Once per request: this also runs each time the tab comes back on screen, and a second
        // pass would take the book it has just pushed off again.
        guard navigator.requestID != handledRequest else { return }
        handledRequest = navigator.requestID
        guard navigator.tab == tab, let routes = routes(for: navigator.destination) else { return }
        if !routes.isEmpty {
            navigation.path = NavigationPath(routes)
        } else if navigator.requestID != navigator.tabRequestID {
            // Asked for itself, the tab starts from its root. Only choosing it in the tab bar
            // keeps what it shows.
            navigation.path = NavigationPath()
        }
        if let book = navigator.pendingBook {
            navigator.pendingBook = nil
            navigation.path.append(BrowseRoute.book(book))
        }
    }

    /// What `destination` puts on this tab's stack (empty: the tab's root); `nil` when it is
    /// not shown here.
    private func routes(for destination: AppNavigator.Destination) -> [BrowseRoute]? {
        TabStackRoutes.routes(for: destination, on: tab, shelf: shelf(_:))
    }

    private func shelf(_ id: Int64) -> ShelfSummary? {
        try? app.store.shelves().first { $0.id == id }
    }
}

enum TabStackRoutes {
    /// What `destination` puts on `tab`'s stack (empty: the tab's root); `nil` when it is
    /// not shown on this tab.
    static func routes(
        for destination: AppNavigator.Destination,
        on tab: AppNavigator.Tab,
        shelf: (Int64) -> ShelfSummary?
    ) -> [BrowseRoute]? {
        switch (tab, destination) {
        case (.home, .home), (.library, .library), (.search, .search), (.settings, .settings):
            return []
        case (.home, .recentlyAdded):
            return [.recentlyAdded]
        case (.home, .shelves):
            return [.shelves]
        case (.home, .shelf(let id)):
            return [shelf(id).map(BrowseRoute.shelf) ?? .shelves]
        case (.settings, .attention):
            return [.attention]
        case (.settings, .wishlist):
            return [.wishlist]
        case (.settings, .uploads):
            return [.uploads]
        case (.settings, .admin):
            return [.admin]
        default:
            return nil
        }
    }
}

/// Pure scroll-threshold logic for hiding an iPhone root tab's navigation header after the user
/// scrolls down past it. Hysteresis exceeds the bar height so collapsing/expanding the navigation
/// bar never feeds back into `contentInsets.top` and oscillates or jumps the scroll position.
struct TabHeaderScrollPolicy: Equatable, Sendable {
    /// Scroll distance past the top rest position before hiding the header.
    var hideThreshold: CGFloat
    /// Scroll distance from the top rest position below which a hidden header reappears.
    var showThreshold: CGFloat = 2

    static let standard = TabHeaderScrollPolicy(hideThreshold: 24)
    static let withSearchBar = TabHeaderScrollPolicy(hideThreshold: 68)

    enum ScrollZone: Equatable, Sendable {
        case show
        case hold
        case hide
    }

    func zone(scrolledFromTop: CGFloat, isPinnedVisible: Bool) -> ScrollZone {
        guard !isPinnedVisible else { return .show }
        if scrolledFromTop > hideThreshold { return .hide }
        if scrolledFromTop <= showThreshold { return .show }
        return .hold
    }

    func nextHiddenState(isHidden: Bool, scrolledFromTop: CGFloat, isPinnedVisible: Bool) -> Bool {
        switch zone(scrolledFromTop: scrolledFromTop, isPinnedVisible: isPinnedVisible) {
        case .show: return false
        case .hide: return true
        case .hold: return isHidden
        }
    }
}

extension View {
    /// Observes a vertical scroll container on an iPhone root tab and toggles `isHidden` once the
    /// user scrolls past the header. No-ops when `enabled` is false (iPad sidebar or pushed views).
    func trackRootTabHeaderScroll(
        isHidden: Binding<Bool>,
        enabled: Bool,
        isPinnedVisible: Bool = false,
        hasSearchBar: Bool = false
    ) -> some View {
        modifier(RootTabHeaderScrollTracker(
            isHidden: isHidden,
            enabled: enabled,
            isPinnedVisible: isPinnedVisible,
            policy: hasSearchBar ? .withSearchBar : .standard
        ))
    }

    /// Hides the root tab's collapsed header chrome (title text and top scroll-edge blur) when
    /// scrolled down while keeping `UINavigationBar` mounted and its bar background style
    /// consistent with pushed screens, so interactive swipe-back never splits the navigation bar,
    /// drops a pushed title, or shifts the back chevron. Leaves iPad and pushed screens untouched.
    func rootTabHeaderStyle(title: String, isHidden: Bool, enabled: Bool) -> some View {
        let hideChrome = enabled && isHidden
        return self
            .navigationTitle(hideChrome ? "" : title)
            .toolbarTitleDisplayMode(enabled ? .inlineLarge : .automatic)
            // Keep UINavigationBar explicitly visible even when the title is cleared and there are
            // no toolbar items (Settings, Home, scrolled Library). Under `.automatic`, SwiftUI's
            // BarAppearanceBridge calls `setNavigationBarHidden(true)`, which shrinks
            // `UICollectionView.adjustedContentInset.top` by the bar height and creates an infinite
            // feedback loop with `onScrollGeometryChange` on `Form` and `List` (100% CPU, 0x8BADF00D).
            .toolbar(enabled ? .visible : .automatic, for: .navigationBar)
            .scrollEdgeEffectHidden(hideChrome, for: .top)
    }
}

private struct RootTabHeaderScrollTracker: ViewModifier {
    @Binding var isHidden: Bool
    let enabled: Bool
    let isPinnedVisible: Bool
    let policy: TabHeaderScrollPolicy

    func body(content: Content) -> some View {
        content
            // Compute the hysteresis zone purely from scroll geometry without reading `isHidden`,
            // so toggling `isHidden` never feeds back into `onScrollGeometryChange`.
            .onScrollGeometryChange(for: TabHeaderScrollPolicy.ScrollZone.self) { geometry in
                guard enabled, !isPinnedVisible else { return .show }
                let scrollable = geometry.contentSize.height > geometry.containerSize.height + 1
                guard scrollable else { return .show }
                let scrolledFromTop = geometry.contentOffset.y + geometry.contentInsets.top
                return policy.zone(scrolledFromTop: scrolledFromTop, isPinnedVisible: false)
            } action: { _, zone in
                let next: Bool
                switch zone {
                case .show: next = false
                case .hide: next = true
                case .hold: return
                }
                guard isHidden != next else { return }
                withAnimation(.easeInOut(duration: 0.22)) {
                    isHidden = next
                }
            }
            .onChange(of: isPinnedVisible) { _, pinned in
                if pinned, isHidden {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isHidden = false
                    }
                }
            }
            .onChange(of: enabled) { _, active in
                if !active, isHidden {
                    isHidden = false
                }
            }
    }
}

extension View {
    /// A sideways swipe on a tab's first screen interactively slides in the next or previous
    /// tab. `canSwipe` says whether there is a tab to move to in that direction (`+1`, `-1`):
    /// where there is none the screen only gives a little.
    func tabSwipe(canSwipe: @escaping (Int) -> Bool, _ onSwipe: @escaping (Int) -> Void) -> some View {
        background {
            TabSwipeInstaller(canSwipe: canSwipe, onSwipe: onSwipe).frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }
}

/// Pure gesture math for interactive tab swiping (commit/cancel decisions, edge rubber-banding,
/// and velocity-matched spring completion).
enum TabSwipePhysics {
    /// Drag distance fraction of screen width needed to commit without a flick.
    static let commitFraction: CGFloat = 0.28
    /// Flick velocity (pt/s) toward the target tab that commits a short swipe.
    static let flickVelocity: CGFloat = 450
    /// Velocity (pt/s) back toward the original tab that cancels even a long drag.
    static let reverseCancelVelocity: CGFloat = 250
    /// Minimum horizontal travel (pt) before a fast flick commits.
    static let minimumFlickDistance: CGFloat = 14

    /// Whether lifting the finger at `translation` and `velocity` commits moving to `offset` (±1).
    static func shouldCommit(translation: CGFloat, velocity: CGFloat, width: CGFloat, offset: Int) -> Bool {
        guard offset != 0, width > 0 else { return false }
        let directedDistance = offset > 0 ? -translation : translation
        let directedVelocity = offset > 0 ? -velocity : velocity
        guard directedDistance > 0 else { return false }
        if directedVelocity < -reverseCancelVelocity { return false }
        if directedDistance >= width * commitFraction { return true }
        return directedVelocity >= flickVelocity && directedDistance >= minimumFlickDistance
    }

    /// Asymptotic rubber-band offset when dragging past the first or last tab.
    static func rubberBand(offset: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0, offset != 0 else { return 0 }
        let distance = abs(offset)
        let maxPull = width * 0.20
        let damped = maxPull * (1 - 1 / (distance / (width * 0.55) + 1))
        return offset < 0 ? -damped : damped
    }

    /// Normalised initial spring velocity for `UISpringTimingParameters`.
    static func initialSpringVelocity(gestureVelocity: CGFloat, remainingDistance: CGFloat) -> CGFloat {
        guard abs(remainingDistance) > 1 else { return 0 }
        return min(max(abs(gestureVelocity) / abs(remainingDistance), 0), 12)
    }

    /// Horizontal translation for the tab bar's selection pill at normalised drag `progress`.
    static func pillTranslation(progress: CGFloat, fromSlotX: CGFloat, toSlotX: CGFloat) -> CGFloat {
        let clamped = min(max(progress, 0), 1)
        return (toSlotX - fromSlotX) * clamped
    }

    /// Subtle edge resistance applied to the tab bar pill when dragging past the first or last tab.
    static func pillEdgeRubberBand(resistedOffset: CGFloat, containerWidth: CGFloat, slotStep: CGFloat) -> CGFloat {
        guard containerWidth > 0, slotStep != 0 else { return 0 }
        return (-resistedOffset / containerWidth) * abs(slotStep) * 0.25
    }

    /// Current selected index and visible tab count in `tabs`.
    @MainActor
    static func currentTabState(in tabs: UITabBarController) -> (index: Int, count: Int)? {
        let uiTabs = tabs.tabs.filter { !$0.isHidden }
        if !uiTabs.isEmpty {
            let currentIndex: Int?
            if let selectedTab = tabs.selectedTab {
                currentIndex = uiTabs.firstIndex { $0 === selectedTab }
            } else if let selectedVC = tabs.selectedViewController {
                currentIndex = uiTabs.firstIndex { $0.viewController === selectedVC }
            } else {
                currentIndex = nil
            }
            guard let currentIndex else { return nil }
            return (currentIndex, uiTabs.count)
        }
        guard let controllers = tabs.viewControllers, !controllers.isEmpty else { return nil }
        let currentIndex: Int?
        if let selectedVC = tabs.selectedViewController {
            currentIndex = controllers.firstIndex { $0 === selectedVC }
        } else {
            currentIndex = controllers.indices.contains(tabs.selectedIndex) ? tabs.selectedIndex : nil
        }
        guard let currentIndex else { return nil }
        return (currentIndex, controllers.count)
    }

    /// Lazily resolves only the adjacent tab's view controller (supporting both iOS 18+ `UITab`
    /// and classic `viewControllers`).
    @MainActor
    static func adjacentTabController(in tabs: UITabBarController, offset: Int) -> UIViewController? {
        let uiTabs = tabs.tabs.filter { !$0.isHidden }
        if !uiTabs.isEmpty {
            guard let state = currentTabState(in: tabs), uiTabs.indices.contains(state.index + offset) else { return nil }
            return uiTabs[state.index + offset].viewController
        }
        guard let controllers = tabs.viewControllers,
              let state = currentTabState(in: tabs),
              controllers.indices.contains(state.index + offset)
        else { return nil }
        return controllers[state.index + offset]
    }

    /// Resolves the adjacent `UITab` (iOS 18+) or `UIViewController` index for `offset`.
    @MainActor
    static func adjacentTab(in tabs: UITabBarController, offset: Int) -> UITab? {
        let uiTabs = tabs.tabs.filter { !$0.isHidden }
        guard !uiTabs.isEmpty,
              let state = currentTabState(in: tabs),
              uiTabs.indices.contains(state.index + offset)
        else { return nil }
        return uiTabs[state.index + offset]
    }

    /// Synchronously selects `targetTab` (or falls back to `targetController`) on `tabs` without
    /// advancing relatively, so calling it alongside `onSwipe` is strictly idempotent.
    @MainActor
    static func selectTab(_ targetTab: UITab?, controller targetController: UIViewController, in tabs: UITabBarController) {
        if let targetTab {
            if tabs.selectedTab !== targetTab {
                tabs.selectedTab = targetTab
            }
            return
        }
        if let controllers = tabs.viewControllers,
           let index = controllers.firstIndex(where: { $0 === targetController }),
           tabs.selectedIndex != index {
            tabs.selectedIndex = index
        }
    }
}

/// Tracks the floating tab bar's selection pill during an interactive tab swipe using only public
/// `UIView` geometry (no private class names or selectors), so the pill slides 1:1 with the finger
/// and springs cleanly into the destination slot alongside the page transition.
@MainActor
final class TabBarPillTracker {
    weak var pillView: UIView?
    let currentIndex: Int
    let slotFrames: [CGRect]

    init(pillView: UIView, currentIndex: Int, slotFrames: [CGRect]) {
        self.pillView = pillView
        self.currentIndex = currentIndex
        self.slotFrames = slotFrames
    }

    var averageSlotStep: CGFloat {
        guard slotFrames.count >= 2 else { return 0 }
        return (slotFrames[slotFrames.count - 1].minX - slotFrames[0].minX) / CGFloat(slotFrames.count - 1)
    }

    func setProgress(_ progress: CGFloat, offset: Int) {
        let targetIndex = currentIndex + offset
        guard slotFrames.indices.contains(currentIndex), slotFrames.indices.contains(targetIndex) else {
            resetTransform()
            return
        }
        let dx = TabSwipePhysics.pillTranslation(
            progress: progress,
            fromSlotX: slotFrames[currentIndex].minX,
            toSlotX: slotFrames[targetIndex].minX
        )
        pillView?.transform = CGAffineTransform(translationX: dx, y: 0)
    }

    func setEdgeRubberBand(resistedOffset: CGFloat, containerWidth: CGFloat) {
        let dx = TabSwipePhysics.pillEdgeRubberBand(
            resistedOffset: resistedOffset,
            containerWidth: containerWidth,
            slotStep: averageSlotStep
        )
        pillView?.transform = CGAffineTransform(translationX: dx, y: 0)
    }

    func resetTransform() {
        pillView?.transform = .identity
    }

    static func make(for tabs: UITabBarController) -> TabBarPillTracker? {
        guard let state = TabSwipePhysics.currentTabState(in: tabs), state.count >= 2 else { return nil }
        return find(in: tabs.tabBar, currentIndex: state.index, tabCount: state.count)
    }

    private static func find(in root: UIView, currentIndex: Int, tabCount: Int) -> TabBarPillTracker? {
        for child in root.subviews {
            if let found = matchPlatter(child, currentIndex: currentIndex, tabCount: tabCount) {
                return found
            }
            if let nested = find(in: child, currentIndex: currentIndex, tabCount: tabCount) {
                return nested
            }
        }
        return nil
    }

    private static func matchPlatter(_ platter: UIView, currentIndex: Int, tabCount: Int) -> TabBarPillTracker? {
        guard platter.bounds.width > 0 else { return nil }
        let rtl = platter.effectiveUserInterfaceLayoutDirection == .rightToLeft
        var slotFrames: [CGRect]?
        var slotContainers = Set<ObjectIdentifier>()

        for child in platter.subviews {
            guard child.subviews.count == tabCount else { continue }
            let sorted = child.subviews.map(\.frame).sorted { rtl ? ($0.minX > $1.minX) : ($0.minX < $1.minX) }
            guard looksLikeTabSlots(sorted, rtl: rtl) else { continue }
            slotContainers.insert(ObjectIdentifier(child))
            if slotFrames == nil { slotFrames = sorted }
        }

        guard let slots = slotFrames, slots.indices.contains(currentIndex) else { return nil }
        let expected = slots[currentIndex]

        for child in platter.subviews {
            guard !slotContainers.contains(ObjectIdentifier(child)),
                  child.layer.compositingFilter == nil,
                  child.bounds.width < platter.bounds.width * 0.95,
                  framesMatch(child.frame, expected, tolerance: 2)
            else { continue }
            return TabBarPillTracker(pillView: child, currentIndex: currentIndex, slotFrames: slots)
        }
        return nil
    }

    private static func looksLikeTabSlots(_ frames: [CGRect], rtl: Bool) -> Bool {
        guard let first = frames.first, first.width > 20, first.height > 20 else { return false }
        var previousMinX = first.minX
        for frame in frames.dropFirst() {
            let ordered = rtl ? (frame.minX < previousMinX - 4) : (frame.minX > previousMinX + 4)
            guard frame.width > 20,
                  abs(frame.height - first.height) <= 2,
                  ordered
            else { return false }
            previousMinX = frame.minX
        }
        return true
    }

    private static func framesMatch(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tolerance
            && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance
            && abs(a.height - b.height) <= tolerance
    }
}

/// Installs one interactive pan recogniser on the controller hosting the tabs. UIKit, because
/// the swipe has to give way to things SwiftUI gestures cannot see (list row swipe actions, the
/// back swipe of a pushed screen, sideways scrolling, switches and sliders) and directly drives
/// the adjacent tab's view 1:1 with the finger underneath the floating tab bar.
private struct TabSwipeInstaller: UIViewRepresentable {
    let canSwipe: (Int) -> Bool
    let onSwipe: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        context.coordinator.canSwipe = canSwipe
        context.coordinator.onSwipe = onSwipe
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            // The view of the nearest controller: the tabs are inside it, sheets are not.
            var responder: UIResponder? = next
            while let current = responder, !(current is UIViewController) { responder = current.next }
            if let host = (responder as? UIViewController)?.view { coordinator?.install(on: host) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canSwipe: ((Int) -> Bool)?
        var onSwipe: ((Int) -> Void)?
        private var recognizer: UIPanGestureRecognizer?
        /// SwiftUI's gesture recognisers under the touch (they carry button presses).
        private let pressRecognizers = NSHashTable<UIGestureRecognizer>.weakObjects()
        /// Vertical scroll recognisers running under the finger, cancelled once a tab drag locks in.
        private let scrollRecognizers = NSHashTable<UIGestureRecognizer>.weakObjects()
        /// The active interactive drag, if any.
        private var drag: ActiveDrag?
        /// Blocks starting a new drag while the previous finish/cancel spring is settling.
        private var isAnimating = false

        private struct StagedTarget {
            let offset: Int
            let tab: UITab?
            let controller: UIViewController
            let view: UIView
            let wasInContainer: Bool
            let wasHidden: Bool
            let originalBackground: UIColor?
            let adjustedBackground: Bool
            let beganAppearance: Bool
        }

        private struct ActiveDrag {
            weak var tabBarController: UITabBarController?
            weak var currentController: UIViewController?
            weak var currentView: UIView?
            weak var container: UIView?
            var target: StagedTarget?
            var seamView: EdgeShadowView?
            var pill: TabBarPillTracker?
        }

        /// Soft directional shadow drawn at the seam between the outgoing and incoming tabs.
        private final class EdgeShadowView: UIView {
            override class var layerClass: AnyClass { CAGradientLayer.self }

            private var gradient: CAGradientLayer { layer as! CAGradientLayer }

            func configure(leadingEdge: Bool) {
                isUserInteractionEnabled = false
                let dark = UIColor.black.withAlphaComponent(0.12).cgColor
                let clear = UIColor.clear.cgColor
                // Shadow trails slightly off the incoming page onto the outgoing page.
                gradient.colors = leadingEdge ? [clear, dark] : [dark, clear]
                gradient.startPoint = CGPoint(x: 0, y: 0.5)
                gradient.endPoint = CGPoint(x: 1, y: 0.5)
            }
        }

        func install(on view: UIView) {
            guard recognizer?.view !== view else { return }
            uninstall()
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            view.addGestureRecognizer(pan)
            recognizer = pan
        }

        func uninstall() {
            tearDownDrag(resetCurrentTransform: true)
            if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizer = nil
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            guard let hostView = pan.view else { return }
            switch pan.state {
            case .began:
                cancelCompetingRecognizers()
                beginDrag(pan, in: hostView)
            case .changed:
                updateDrag(pan, in: hostView)
            case .ended:
                finishDrag(pan, in: hostView, cancelled: false)
            case .cancelled, .failed:
                finishDrag(pan, in: hostView, cancelled: true)
            default:
                break
            }
        }

        private func cancelCompetingRecognizers() {
            // Cancel SwiftUI's button press (so lifting the finger does not open a grid cell)
            // and vertical scrolling underneath (so the list stays still while sliding sideways).
            for pressed in pressRecognizers.allObjects where pressed.isEnabled {
                pressed.isEnabled = false
                pressed.isEnabled = true
            }
            for scroll in scrollRecognizers.allObjects where scroll.isEnabled {
                scroll.isEnabled = false
                scroll.isEnabled = true
            }
            pressRecognizers.removeAllObjects()
            scrollRecognizers.removeAllObjects()
        }

        private func beginDrag(_ pan: UIPanGestureRecognizer, in hostView: UIView) {
            tearDownDrag(resetCurrentTransform: true)
            let location = pan.location(in: hostView)
            guard let touched = hostView.hitTest(location, with: nil),
                  let tabs = Self.tabBarController(allowingSwipeFrom: touched),
                  let currentVC = tabs.selectedTab?.viewController ?? tabs.selectedViewController,
                  let currentView = currentVC.view,
                  let container = currentView.superview
            else {
                return
            }

            drag = ActiveDrag(
                tabBarController: tabs,
                currentController: currentVC,
                currentView: currentView,
                container: container,
                target: nil,
                seamView: nil,
                pill: TabBarPillTracker.make(for: tabs)
            )
            updateDrag(pan, in: hostView)
        }

        private func updateDrag(_ pan: UIPanGestureRecognizer, in hostView: UIView) {
            guard let container = drag?.container,
                  let currentView = drag?.currentView,
                  let tabs = drag?.tabBarController
            else { return }

            let width = container.bounds.width
            guard width > 0 else { return }

            let rawX = pan.translation(in: container).x
            let velocityX = pan.velocity(in: container).x
            let desiredOffset: Int
            if rawX < 0 {
                desiredOffset = 1
            } else if rawX > 0 {
                desiredOffset = -1
            } else if velocityX != 0 {
                desiredOffset = velocityX < 0 ? 1 : -1
            } else {
                desiredOffset = 0
            }

            if desiredOffset != 0 {
                ensureTarget(offset: desiredOffset, in: tabs, container: container, currentView: currentView)
            } else {
                clearStagedTarget()
            }

            if let target = drag?.target {
                // Clamp so the incoming view never overshoots past 0 or reverses past its edge.
                let dx: CGFloat = target.offset > 0 ? min(0, max(-width, rawX)) : max(0, min(width, rawX))
                currentView.transform = CGAffineTransform(translationX: dx, y: 0)
                target.view.transform = CGAffineTransform(translationX: dx + CGFloat(target.offset) * width, y: 0)
                drag?.pill?.setProgress(abs(dx) / width, offset: target.offset)
                positionSeam(dx: dx, width: width, offset: target.offset)
            } else {
                let resisted = TabSwipePhysics.rubberBand(offset: rawX, width: width)
                currentView.transform = CGAffineTransform(translationX: resisted, y: 0)
                drag?.pill?.setEdgeRubberBand(resistedOffset: resisted, containerWidth: width)
            }
        }

        private func ensureTarget(offset: Int, in tabs: UITabBarController, container: UIView, currentView: UIView) {
            if drag?.target?.offset == offset { return }
            clearStagedTarget()

            // No tab to move to that way (the first or last one): the screen rubber-bands.
            guard canSwipe?(offset) ?? true else { return }
            let targetTab = TabSwipePhysics.adjacentTab(in: tabs, offset: offset)
            guard let targetVC = targetTab?.viewController ?? TabSwipePhysics.adjacentTabController(in: tabs, offset: offset),
                  targetVC !== drag?.currentController
            else { return }

            targetVC.loadViewIfNeeded()
            guard let targetView = targetVC.view, targetView !== currentView else { return }

            let wasInContainer = targetView.superview === container
            let wasHidden = targetView.isHidden
            let originalBackground = targetView.backgroundColor
            let needsOpaqueBackground = originalBackground == nil || originalBackground == .clear

            UIView.performWithoutAnimation {
                targetView.transform = .identity
                targetView.frame = container.bounds
                targetView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                if needsOpaqueBackground {
                    targetView.backgroundColor = .systemBackground
                }
                if wasInContainer {
                    targetView.isHidden = false
                    container.bringSubviewToFront(targetView)
                } else {
                    container.insertSubview(targetView, aboveSubview: currentView)
                }
                // Run the target's appearance transition while staged so UITabBarController
                // propagates safe-area insets and NavigationStack positions its title below the
                // status bar from frame 1 (even on an unvisited tab's very first swipe).
                targetVC.beginAppearanceTransition(true, animated: false)
                targetView.setNeedsLayout()
                targetView.layoutIfNeeded()

                let seamWidth: CGFloat = 14
                let seam = EdgeShadowView(frame: CGRect(x: 0, y: 0, width: seamWidth, height: container.bounds.height))
                seam.configure(leadingEdge: offset > 0)
                seam.autoresizingMask = [.flexibleHeight]
                container.insertSubview(seam, belowSubview: targetView)
                drag?.seamView = seam
            }

            drag?.target = StagedTarget(
                offset: offset,
                tab: targetTab,
                controller: targetVC,
                view: targetView,
                wasInContainer: wasInContainer,
                wasHidden: wasHidden,
                originalBackground: originalBackground,
                adjustedBackground: needsOpaqueBackground,
                beganAppearance: true
            )
        }

        private func positionSeam(dx: CGFloat, width: CGFloat, offset: Int) {
            guard let seam = drag?.seamView else { return }
            let seamWidth = seam.bounds.width
            let progress = min(1, abs(dx) / max(width, 1))
            // Fade the seam smoothly near both endpoints so it never pops at 0% or 100%.
            seam.alpha = min(1, progress * 5) * min(1, (1 - progress) * 5)
            let x = offset > 0 ? (width + dx - seamWidth) : (dx)
            seam.frame = CGRect(x: x, y: 0, width: seamWidth, height: seam.superview?.bounds.height ?? seam.bounds.height)
        }

        private func clearStagedTarget() {
            drag?.seamView?.removeFromSuperview()
            drag?.seamView = nil
            guard let target = drag?.target else { return }
            drag?.target = nil
            restoreTargetAfterCancel(target, tabs: drag?.tabBarController)
        }

        private func restoreTargetAfterCancel(_ target: StagedTarget, tabs: UITabBarController?, committed: Bool = false) {
            target.view.transform = .identity
            if target.adjustedBackground {
                target.view.backgroundColor = target.originalBackground
            }
            if target.beganAppearance {
                if committed {
                    target.controller.endAppearanceTransition()
                } else {
                    target.controller.beginAppearanceTransition(false, animated: false)
                    target.controller.endAppearanceTransition()
                }
            }
            let isSelected = tabs?.selectedViewController === target.controller
                || tabs?.selectedTab?.viewController === target.controller
            guard !isSelected else { return }
            if target.wasInContainer {
                target.view.isHidden = target.wasHidden
            } else {
                target.view.removeFromSuperview()
            }
        }

        private func finishDrag(_ pan: UIPanGestureRecognizer, in hostView: UIView, cancelled: Bool) {
            guard let active = drag,
                  let container = active.container,
                  let currentView = active.currentView
            else {
                // Fallback if UIKit hierarchy prevented interactive staging.
                if !cancelled {
                    let moved = pan.translation(in: hostView)
                    let speed = pan.velocity(in: hostView)
                    if abs(moved.x) > abs(moved.y) * 1.4,
                       TabSwipePhysics.shouldCommit(translation: moved.x, velocity: speed.x,
                                                    width: hostView.bounds.width, offset: moved.x < 0 ? 1 : -1) {
                        onSwipe?(moved.x < 0 ? 1 : -1)
                    }
                }
                tearDownDrag(resetCurrentTransform: true)
                return
            }

            let width = container.bounds.width
            let rawX = pan.translation(in: container).x
            let velocityX = pan.velocity(in: container).x
            let target = active.target
            let seam = active.seamView
            let tabs = active.tabBarController
            let pill = active.pill

            let commit = !cancelled && target.map {
                TabSwipePhysics.shouldCommit(translation: rawX, velocity: velocityX, width: width, offset: $0.offset)
            } ?? false

            isAnimating = true
            drag = nil

            if commit, let target {
                let offset = target.offset
                let clampedX: CGFloat = offset > 0 ? min(0, max(-width, rawX)) : max(0, min(width, rawX))
                let remaining = width - abs(clampedX)
                let initialVelocity = TabSwipePhysics.initialSpringVelocity(gestureVelocity: velocityX, remainingDistance: remaining)
                let timing = UISpringTimingParameters(dampingRatio: 0.94, initialVelocity: CGVector(dx: initialVelocity, dy: 0))
                let animator = UIViewPropertyAnimator(duration: 0.28, timingParameters: timing)
                animator.addAnimations {
                    currentView.transform = CGAffineTransform(translationX: -CGFloat(offset) * width, y: 0)
                    target.view.transform = .identity
                    pill?.setProgress(1, offset: offset)
                    seam?.alpha = 0
                    if let seam {
                        let finalX = offset > 0 ? -seam.bounds.width : width
                        seam.frame = CGRect(x: finalX, y: 0, width: seam.bounds.width, height: seam.bounds.height)
                    }
                }
                animator.addCompletion { [weak self] _ in
                    guard let self else { return }
                    seam?.removeFromSuperview()
                    // Hold the finished frame for one tick with a snapshot while we restore our
                    // temporary staging so UITabBarController performs a completely clean native
                    // tab switch underneath with zero flash.
                    let cover = target.view.snapshotView(afterScreenUpdates: false)
                    UIView.performWithoutAnimation {
                        if let cover {
                            cover.frame = container.bounds
                            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                            container.addSubview(cover)
                        }
                        self.restoreTargetAfterCancel(target, tabs: tabs, committed: true)
                        currentView.transform = .identity
                        self.onSwipe?(offset)
                        pill?.resetTransform()
                        if let tabs {
                            TabSwipePhysics.selectTab(target.tab, controller: target.controller, in: tabs)
                            tabs.tabBar.layoutIfNeeded()
                        }
                    }
                    self.removeCoverAfterTabSwitch(cover, target: target.controller, in: tabs, remainingFrames: 6)
                }
                animator.startAnimation()
            } else {
                let remaining = abs(currentView.transform.tx)
                let initialVelocity = TabSwipePhysics.initialSpringVelocity(gestureVelocity: velocityX, remainingDistance: max(remaining, 20))
                let timing = UISpringTimingParameters(dampingRatio: 0.90, initialVelocity: CGVector(dx: initialVelocity, dy: 0))
                let animator = UIViewPropertyAnimator(duration: 0.26, timingParameters: timing)
                animator.addAnimations {
                    currentView.transform = .identity
                    if let target {
                        target.view.transform = CGAffineTransform(translationX: CGFloat(target.offset) * width, y: 0)
                    }
                    pill?.resetTransform()
                    seam?.alpha = 0
                }
                animator.addCompletion { [weak self] _ in
                    seam?.removeFromSuperview()
                    currentView.transform = .identity
                    pill?.resetTransform()
                    if let target {
                        self?.restoreTargetAfterCancel(target, tabs: tabs)
                    }
                    self?.isAnimating = false
                }
                animator.startAnimation()
            }
        }

        private func removeCoverAfterTabSwitch(_ cover: UIView?, target: UIViewController,
                                               in tabs: UITabBarController?, remainingFrames: Int) {
            DispatchQueue.main.async { [weak self] in
                let switched = tabs?.selectedViewController === target
                    || tabs?.selectedTab?.viewController === target
                if switched || remainingFrames <= 0 {
                    cover?.removeFromSuperview()
                    self?.isAnimating = false
                } else {
                    self?.removeCoverAfterTabSwitch(cover, target: target, in: tabs, remainingFrames: remainingFrames - 1)
                }
            }
        }

        private func tearDownDrag(resetCurrentTransform: Bool) {
            clearStagedTarget()
            if resetCurrentTransform {
                drag?.currentView?.transform = .identity
                drag?.pill?.resetTransform()
            }
            drag = nil
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard !isAnimating else { return false }
            if let canSwipe, !canSwipe(1), !canSwipe(-1) { return false }
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let speed = pan.velocity(in: view)
            guard abs(speed.x) > abs(speed.y) * 1.4 else { return false }
            guard let touched = view.hitTest(pan.location(in: view), with: nil) else { return false }
            return Self.tabBarController(allowingSwipeFrom: touched) != nil
        }

        /// Whether a swipe starting on `touched` may change the tab: inside the tab bar
        /// controller, on the first screen of the tab's stack, with the tab bar showing, and not
        /// on something that uses sideways movement itself.
        static func allowsTabSwipe(from touched: UIView) -> Bool {
            tabBarController(allowingSwipeFrom: touched) != nil
        }

        static func tabBarController(allowingSwipeFrom touched: UIView) -> UITabBarController? {
            var foundTabs: UITabBarController?
            var responder: UIResponder? = touched
            while let current = responder {
                switch current {
                case is UIControl, is UINavigationBar, is UITabBar, is UIToolbar, is UISearchBar:
                    return nil
                case let scroll as UIScrollView where scroll.contentSize.width > scroll.bounds.width + 1:
                    return nil
                case let navigation as UINavigationController:
                    if navigation.viewControllers.count > 1 { return nil }
                    if navigation.topViewController?.navigationItem.searchController?.isActive == true { return nil }
                case let tabs as UITabBarController:
                    // Hidden while selecting books: the bulk action bar is there instead.
                    if tabs.isTabBarHidden { return nil }
                    foundTabs = tabs
                default:
                    break
                }
                responder = current.next
            }
            return foundTabs
        }

        /// The swipe runs beside everything else: SwiftUI's own recogniser has already begun
        /// (for the button under the finger) by the time the finger moves, and would otherwise
        /// keep this one from starting; vertical scrolling is cancelled once the drag begins.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            if String(describing: type(of: other)).hasSuffix("ResponderGestureRecognizer") {
                pressRecognizers.add(other)
            } else if let scroll = other.view as? UIScrollView,
                      other === scroll.panGestureRecognizer,
                      scroll.contentSize.width <= scroll.bounds.width + 1 {
                scrollRecognizers.add(other)
            }
            return true
        }

        /// A list row's swipe actions come first: the tab changes only where a row has none
        /// for that direction.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && String(describing: type(of: other)).contains("SwipeAction")
        }
    }
}
