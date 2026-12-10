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
    /// Top-level places. On iPhone most share a tab: Recently Added, the shelf list and a shelf
    /// are pushed on the Library tab (from its Filters); Needs Attention, the Wishlist, Uploads
    /// and administration live under Settings.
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
        #if SHELFMARK
        /// Search, downloads and requests on the Shelfmark server (only while connected).
        case shelfmark
        #endif
    }

    /// iPhone tabs.
    enum Tab: Hashable {
        case library
        #if SHELFMARK
        /// Search on the Shelfmark server; only while connected and switched on in Settings.
        case findBook
        #endif
        case settings
    }

    #if SHELFMARK
    /// Whether the tab bar has a Find Book tab now. Set by the Shelfmark center, which knows
    /// the connection and the setting; without the tab, Shelfmark is pushed under Settings.
    @ObservationIgnored var hasFindBookTab: @MainActor () -> Bool = { false }
    #endif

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
    /// A book Recently Added marks as just arrived (set when a download reaches the library).
    var highlightedBook: Int?

    var tab: Tab {
        get { tab(for: destination) }
        set {
            guard newValue != tab else { return }
            destination = switch newValue {
            case .library: .library
            #if SHELFMARK
            case .findBook: .shelfmark
            #endif
            case .settings: .settings
            }
            tabRequestID = requestID
        }
    }

    func tab(for destination: Destination) -> Tab {
        switch destination {
        case .library, .recentlyAdded, .shelves, .shelf: .library
        case .attention, .wishlist, .uploads, .admin, .settings: .settings
        #if SHELFMARK
        case .shelfmark: hasFindBookTab() ? .findBook : .settings
        #endif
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
        // pushed inside a tab (Recently Added, a shelf, Needs Attention) cannot take a second
        // push, so the book opens on the Library itself, which pops that place first.
        let keeps: Bool = switch destination {
        case .library: true
        case .recentlyAdded, .shelves, .attention, .wishlist, .shelf: !usesTabs
        case .uploads, .admin, .settings: false
        #if SHELFMARK
        case .shelfmark: false
        #endif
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
