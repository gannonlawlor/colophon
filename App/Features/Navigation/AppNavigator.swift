import CoreTransferable
import Foundation
import LibraryStore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Where the app is: the iPad sidebar selection, the iPhone tab, and a book to open on top.
/// Keyboard commands, deep links, Spotlight and App Intents all navigate through it.
@MainActor
@Observable
final class AppNavigator {
    /// Top-level places. On iPhone most share a tab: Recently Added and the shelves are
    /// pushed on the Home tab (from its sections); Needs Attention, the Wishlist, Uploads and
    /// administration live under Settings.
    enum Destination: Hashable {
        case home
        case library
        case search
        case recentlyAdded
        case attention
        case shelves
        /// A shelf by local id (`ShelfSummary.id`).
        case shelf(Int64)
        case wishlist
        case uploads
        case admin
        case settings
    }

    /// iPhone tabs, in tab bar order.
    enum Tab: Hashable, CaseIterable {
        case home
        case library
        case search
        case settings
    }

    /// Whether a swipe can move to the tab after (`+1`) or before (`-1`) the current one.
    func canSelectAdjacentTab(_ offset: Int) -> Bool {
        let tabs = Tab.allCases
        guard let index = tabs.firstIndex(of: tab) else { return false }
        return tabs.indices.contains(index + offset)
    }

    /// Moves to the tab after (`+1`) or before (`-1`) the current one; stops at either end.
    /// Returns whether the tab changed.
    @discardableResult
    func selectAdjacentTab(_ offset: Int) -> Bool {
        let tabs = Tab.allCases
        guard let index = tabs.firstIndex(of: tab), tabs.indices.contains(index + offset) else { return false }
        tab = tabs[index + offset]
        return true
    }

    /// Counts explicit programmatic requests to open Search (deep link, shortcut), not tab-bar
    /// switches or swipes, so switching to the Search tab does not pop the keyboard up unasked.
    private(set) var searchActivations = 0

    var destination: Destination = .home {
        didSet { if destination != oldValue { requestID += 1 } }
    }
    /// A book to show on top of the destination (deep link, Spotlight, intent); cleared by the
    /// screen that shows it.
    var pendingBook: Int?
    /// Changes on every explicit navigation, so stacks can pop to their root.
    private(set) var requestID = 0
    /// The request that only chose a tab in the tab bar. Its stack keeps what it shows (coming
    /// back to the Home tab does not close Recently Added).
    private(set) var tabRequestID = -1

    var tab: Tab {
        get { Self.tab(for: destination) }
        set {
            guard newValue != tab else { return }
            destination = switch newValue {
            case .home: .home
            case .library: .library
            case .settings: .settings
            case .search: .search
            }
            tabRequestID = requestID
        }
    }

    static func tab(for destination: Destination) -> Tab {
        switch destination {
        case .home, .recentlyAdded, .shelves, .shelf: .home
        case .library: .library
        case .search: .search
        case .attention, .wishlist, .uploads, .admin, .settings: .settings
        }
    }

    /// Shows `destination`, and optionally a book on top of it.
    func open(_ destination: Destination, book: Int? = nil) {
        self.destination = destination
        requestID += 1
        pendingBook = book
        if destination == .search, book == nil { searchActivations += 1 }
    }

    /// True with tabs (iPhone, compact iPad windows); set by `AdaptiveRootView`.
    var usesTabs = true

    func openBook(_ id: Int) {
        // A book opens over what is showing when that is a list of books. With tabs, a place
        // pushed under Settings (Needs Attention, the Wishlist) cannot take a second push, so
        // the book opens on the Library instead.
        let keeps: Bool = switch destination {
        case .home, .library, .search, .recentlyAdded, .shelves, .shelf: true
        case .attention, .wishlist: !usesTabs
        case .uploads, .admin, .settings: false
        }
        if !keeps { destination = .library }
        pendingBook = id
        requestID += 1
    }
}

/// A book dragged out of a list or grid (onto a sidebar shelf; as text into other apps).
struct BookDragItem: Codable, Transferable, Hashable {
    var id: Int
    var title: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .colophonBook)
        ProxyRepresentation(exporting: \.title)
    }
}

extension UTType {
    /// Declared in Info.plist (`UTExportedTypeDeclarations`).
    static let colophonBook = UTType(exportedAs: "com.jackabee.colophon.book")
}

extension EnvironmentValues {
    /// Appends a `BrowseRoute` onto the enclosing `NavigationStack`'s `NavigationPath`, so buttons
    /// inside `List` rows (where `NavigationLink` would turn the whole row into one link) can push
    /// through the same path as `NavigationLink(value:)` without mixing `.navigationDestination(item:)`.
    @Entry var pushBrowseRoute: (BrowseRoute) -> Void = { _ in }
}

/// A `NavigationStack` backed by a `NavigationPath` that exposes `pushBrowseRoute` to descendants.
struct PathNavigationStack<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            content()
        }
        .environment(\.pushBrowseRoute) { path.append($0) }
    }
}

extension View {
    /// Wraps the view in a `PathNavigationStack` when `wrap` is true (tab roots); the iPad sidebar's
    /// detail column supplies one stack itself, because swapping views that each own a stack
    /// in the detail column does not update it.
    @ViewBuilder
    func inNavigationStack(_ wrap: Bool) -> some View {
        if wrap {
            PathNavigationStack { self }
        } else {
            self
        }
    }
}
