import LibraryStore
import SwiftUI
import UIKit

/// A tab's navigation stack on iPhone. What the navigator asks of the tab (a place from the
/// Filters sheet, a link, the widget; a book on top) goes through the same path as the links
/// inside it: a place pushed any other way ends up above what is opened from it.
struct TabStack<Root: View>: View {
    let tab: AppNavigator.Tab
    @ViewBuilder var root: () -> Root

    @Environment(AppModel.self) private var app
    @State private var path = NavigationPath()
    /// The navigator request this stack last acted on.
    @State private var handledRequest: Int?

    var body: some View {
        NavigationStack(path: $path) {
            root().browseDestinations()
        }
        .onChange(of: app.navigator.requestID, initial: true) { follow(app.navigator) }
        // A place that gets its own tab leaves the stack it was pushed on.
        .onChange(of: app.navigator.visibleTabs) { path = NavigationPath() }
    }

    private func follow(_ navigator: AppNavigator) {
        // Once per request: this also runs each time the tab comes back on screen, and a second
        // pass would take the book it has just pushed off again.
        guard navigator.requestID != handledRequest else { return }
        handledRequest = navigator.requestID
        guard navigator.tab == tab, let routes = routes(for: navigator.destination) else { return }
        if !routes.isEmpty {
            path = NavigationPath(routes)
        } else if navigator.requestID != navigator.tabRequestID {
            // Asked for itself, the tab starts from its root. Only choosing it in the tab bar
            // keeps what it shows.
            path = NavigationPath()
        }
        if let book = navigator.pendingBook {
            navigator.pendingBook = nil
            path.append(BrowseRoute.book(book))
        }
    }

    /// What `destination` puts on this tab's stack (empty: the tab's root); `nil` when it is
    /// not shown here.
    private func routes(for destination: AppNavigator.Destination) -> [BrowseRoute]? {
        switch (tab, destination) {
        case (.library, .library), (.recentlyAdded, .recentlyAdded), (.shelves, .shelves):
            return []
        case (.library, .recentlyAdded):
            return [.recentlyAdded]
        case (.library, .shelves):
            return [.shelves]
        case (.library, .shelf(let id)):
            return [shelf(id).map(BrowseRoute.shelf) ?? .shelves]
        case (.shelves, .shelf(let id)):
            return shelf(id).map { [.shelf($0)] } ?? []
        default:
            return nil
        }
    }

    private func shelf(_ id: Int64) -> ShelfSummary? {
        try? app.store.shelves().first { $0.id == id }
    }
}

extension View {
    /// A sideways swipe on a tab's first screen moves to the next or previous tab.
    func tabSwipe(_ onSwipe: @escaping (Int) -> Void) -> some View {
        background { TabSwipeInstaller(onSwipe: onSwipe).frame(width: 0, height: 0).accessibilityHidden(true) }
    }
}

/// Installs one pan recogniser on the view of the controller hosting the tabs. UIKit, because
/// the swipe has to give way to things SwiftUI gestures cannot see: a row's swipe actions,
/// the back swipe of a pushed screen, sideways scrolling, switches and sliders.
private struct TabSwipeInstaller: UIViewRepresentable {
    let onSwipe: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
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
        var onSwipe: ((Int) -> Void)?
        private var recognizer: UIPanGestureRecognizer?
        /// SwiftUI's gesture recognisers under the touch (they carry button presses).
        private let pressRecognizers = NSHashTable<UIGestureRecognizer>.weakObjects()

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
            if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizer = nil
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            if pan.state == .began {
                // The press on a button under the finger (a grid cell) ends here, so lifting
                // the finger does not also open it.
                for pressed in pressRecognizers.allObjects where pressed.isEnabled {
                    pressed.isEnabled = false
                    pressed.isEnabled = true
                }
            }
            guard pan.state == .ended, let view = pan.view else { return }
            let moved = pan.translation(in: view)
            let speed = pan.velocity(in: view)
            guard abs(moved.x) > abs(moved.y) * 1.5 else { return }
            // Far enough, or a short quick flick; and not one that turned back before lifting.
            guard abs(moved.x) > 70 || abs(speed.x) > 600, moved.x * speed.x >= 0 else { return }
            // Swiping left brings in the tab to the right.
            onSwipe?(moved.x < 0 ? 1 : -1)
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let speed = pan.velocity(in: view)
            guard abs(speed.x) > abs(speed.y) * 1.5 else { return false }
            guard let touched = view.hitTest(pan.location(in: view), with: nil) else { return false }
            return Self.allowsTabSwipe(from: touched)
        }

        /// Whether a swipe starting on `touched` may change the tab: inside the tab bar
        /// controller, on the first screen of the tab's stack, with the tab bar showing, and not
        /// on something that uses sideways movement itself.
        static func allowsTabSwipe(from touched: UIView) -> Bool {
            var insideTabs = false
            var responder: UIResponder? = touched
            while let current = responder {
                switch current {
                case is UIControl, is UINavigationBar, is UITabBar, is UIToolbar, is UISearchBar:
                    return false
                case let scroll as UIScrollView where scroll.contentSize.width > scroll.bounds.width + 1:
                    return false
                case let navigation as UINavigationController:
                    if navigation.viewControllers.count > 1 { return false }
                    if navigation.topViewController?.navigationItem.searchController?.isActive == true { return false }
                case let tabs as UITabBarController:
                    // Hidden while selecting books: the bulk action bar is there instead.
                    if tabs.isTabBarHidden { return false }
                    insideTabs = true
                default:
                    break
                }
                responder = current.next
            }
            return insideTabs
        }

        /// The swipe runs beside everything else: SwiftUI's own recogniser has already begun
        /// (for the button under the finger) by the time the finger moves, and would otherwise
        /// keep this one from starting; vertical scrolling goes on underneath.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            if String(describing: type(of: other)).hasSuffix("ResponderGestureRecognizer") { pressRecognizers.add(other) }
            return true
        }

        /// A list row's swipe actions come first: the tab changes only where a row has none
        /// for that direction.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && String(describing: type(of: other)).contains("SwipeAction")
        }
    }
}
