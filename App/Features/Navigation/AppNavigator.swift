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
    /// Top-level places. On iPhone most share a tab: Recently Added and the shelves have a tab
    /// each when switched on in Settings, and are otherwise pushed on the Library tab (from
    /// its Filters); Needs Attention, the Wishlist, Uploads and administration live under
    /// Settings.
    enum Destination: Hashable {
        case library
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

    /// iPhone tabs, in tab bar order. Recently Added and Shelves are optional.
    enum Tab: Hashable, CaseIterable {
        case library
        case recentlyAdded
        case shelves
        case settings
    }

    /// Whether Recently Added and Shelves have a tab (Settings → Tab Bar; off by default).
    /// Without one, the place is reached from the Library's Filters.
    var showsRecentlyAddedTab = false
    var showsShelvesTab = false

    /// The tabs the tab bar shows, in order.
    var visibleTabs: [Tab] {
        Tab.allCases.filter { tab in
            switch tab {
            case .library, .settings: true
            case .recentlyAdded: showsRecentlyAddedTab
            case .shelves: showsShelvesTab
            }
        }
    }

    /// Moves to the tab after (`+1`) or before (`-1`) the current one; stops at either end.
    /// Returns whether the tab changed.
    @discardableResult
    func selectAdjacentTab(_ offset: Int) -> Bool {
        let tabs = visibleTabs
        guard let index = tabs.firstIndex(of: tab), tabs.indices.contains(index + offset) else { return false }
        tab = tabs[index + offset]
        return true
    }


    var destination: Destination = .library {
        didSet { if destination != oldValue { requestID += 1 } }
    }
    /// A book to show on top of the destination (deep link, Spotlight, intent); cleared by the
    /// screen that shows it.
    var pendingBook: Int?
    /// Changes on every explicit navigation, so stacks can pop to their root.
    private(set) var requestID = 0
    /// The request that only chose a tab in the tab bar. Its stack keeps what it shows (coming
    /// back to the Library tab does not close Recently Added).
    private(set) var tabRequestID = -1

    var tab: Tab {
        get { tab(for: destination) }
        set {
            guard newValue != tab else { return }
            destination = switch newValue {
            case .library: .library
            case .recentlyAdded: .recentlyAdded
            case .shelves: .shelves
            case .settings: .settings
            }
            tabRequestID = requestID
        }
    }

    func tab(for destination: Destination) -> Tab {
        switch destination {
        case .library: .library
        case .recentlyAdded: showsRecentlyAddedTab ? .recentlyAdded : .library
        case .shelves, .shelf: showsShelvesTab ? .shelves : .library
        case .attention, .wishlist, .uploads, .admin, .settings: .settings
        }
    }

    /// Shows `destination`, and optionally a book on top of it.
    func open(_ destination: Destination, book: Int? = nil) {
        self.destination = destination
        requestID += 1
        pendingBook = book
    }

    /// True with tabs (iPhone, compact iPad windows); set by `AdaptiveRootView`.
    var usesTabs = true

    func openBook(_ id: Int) {
        // A book opens over what is showing when that is a list of books. With tabs, a place
        // pushed under Settings (Needs Attention, the Wishlist) cannot take a second push, so
        // the book opens on the Library instead.
        let keeps: Bool = switch destination {
        case .library, .recentlyAdded, .shelves, .shelf: true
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

extension View {
    /// Wraps the view in a `NavigationStack` when `wrap` is true (tab roots); the iPad sidebar's
    /// detail column supplies one stack itself, because swapping views that each own a stack
    /// in the detail column does not update it.
    @ViewBuilder
    func inNavigationStack(_ wrap: Bool) -> some View {
        if wrap {
            NavigationStack { self }
        } else {
            self
        }
    }
}
