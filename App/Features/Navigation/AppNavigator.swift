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
    /// Top-level places. On iPhone several share a tab (Needs Attention and Uploads live under
    /// Settings; a shelf under Shelves).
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
        case library, recentlyAdded, shelves, wishlist, settings
    }

    var destination: Destination = .library {
        didSet { if destination != oldValue { requestID += 1 } }
    }
    /// A book to show on top of the destination (deep link, Spotlight, intent); cleared by the
    /// screen that shows it.
    var pendingBook: Int?
    /// Changes on every explicit navigation, so stacks can pop to their root.
    private(set) var requestID = 0
    /// A book Recently Added marks as just arrived (set when a download reaches the library).
    var highlightedBook: Int?

    var tab: Tab {
        get { Self.tab(for: destination) }
        set {
            guard newValue != tab else { return }
            destination = switch newValue {
            case .library: .library
            case .recentlyAdded: .recentlyAdded
            case .shelves: .shelves
            case .wishlist: .wishlist
            case .settings: .settings
            }
        }
    }

    static func tab(for destination: Destination) -> Tab {
        switch destination {
        case .library: .library
        case .recentlyAdded: .recentlyAdded
        case .shelves, .shelf: .shelves
        case .wishlist: .wishlist
        case .attention, .uploads, .admin, .settings: .settings
        #if SHELFMARK
        // No sixth tab: Shelfmark is pushed on the Wishlist tab (also reachable from Settings).
        case .shelfmark: .wishlist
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
        // pushed inside a tab (a shelf, Needs Attention) cannot take a second push, so the book
        // opens on the Library tab instead.
        let keeps: Bool = switch destination {
        case .library, .recentlyAdded, .wishlist, .shelves: true
        case .attention, .shelf: !usesTabs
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
