import LibraryStore
import SwiftUI

// MARK: - PHASE 6 EXTENSION POINT: "Find in Shelfmark"
//
// Phase 6 adds a second server (Shelfmark) that can search for and request a wanted book.
// Register a finder in `WishlistFinders.registered` (e.g. from AppModel once a Shelfmark
// connection exists). Every finder appears as a button on the ISBN result screen and on a
// wishlist item, and in the item's context menu, with the book's ISBN, title and authors.
// Nothing else needs to change here: when the finder's request leads to the book arriving in
// the CWA library, the normal sync marks the wishlist item acquired
// (`LibraryStore.updateWishlistAcquisitions`).

/// The book a finder is asked about.
struct WishlistQuery: Sendable, Hashable {
    var isbn: ISBN?
    var title: String
    var authors: String
}

/// Something that can look for a wanted book elsewhere (Phase 6: Shelfmark).
@MainActor
protocol WishlistFinder {
    /// Stable id (accessibility identifier suffix).
    var id: String { get }
    /// Button title ("Find in Shelfmark").
    var title: String { get }
    var systemImage: String { get }
    /// Whether it can be used now (connected, reachable).
    var isAvailable: Bool { get }
    func find(_ query: WishlistQuery) async
}

@MainActor
enum WishlistFinders {
    /// Empty in Phase 5.
    static var registered: [any WishlistFinder] = []
}

/// The registered finders as a form section; nothing when none is registered.
struct WishlistExtensionActions: View {
    let isbn: ISBN?
    let title: String
    let authors: String

    var body: some View {
        let finders = WishlistFinders.registered
        if !finders.isEmpty, !title.isEmpty {
            Section {
                ForEach(finders, id: \.id) { finder in
                    Button(finder.title, systemImage: finder.systemImage) {
                        Task { await finder.find(WishlistQuery(isbn: isbn, title: title, authors: authors)) }
                    }
                    .disabled(!finder.isAvailable)
                    .accessibilityIdentifier("wishlist.finder.\(finder.id)")
                }
            }
        }
    }
}
