import LibraryStore
import Observation
import SwiftUI

// MARK: - PHASE 6 EXTENSION POINT: "Find in Shelfmark"
//
// Phase 6 adds a second server (Shelfmark) that can search for and request a wanted book.
// AppModel registers its finder in `WishlistFinders.shared` while a Shelfmark connection
// exists (Shelfmark builds only). Every finder appears as a button on the ISBN result screen
// (when the book is not in the library) and on a wishlist item, and in the item's context
// menu, with the book's ISBN, title and authors.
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

/// The registered finders. Observable, so screens update when one is added or removed.
@MainActor
@Observable
final class WishlistFinders {
    static let shared = WishlistFinders()
    private(set) var finders: [any WishlistFinder] = []

    func register(_ finder: any WishlistFinder) {
        finders.removeAll { $0.id == finder.id }
        finders.append(finder)
    }

    func unregister(id: String) {
        finders.removeAll { $0.id == id }
    }
}

/// The registered finders as a form section; nothing when none is registered.
struct WishlistExtensionActions: View {
    let isbn: ISBN?
    let title: String
    let authors: String
    /// Runs after a finder starts (the scan sheet closes itself).
    var onFind: (() -> Void)?

    var body: some View {
        let finders = WishlistFinders.shared.finders
        if !finders.isEmpty, !title.isEmpty {
            Section {
                ForEach(finders, id: \.id) { finder in
                    Button(finder.title, systemImage: finder.systemImage) {
                        onFind?()
                        Task { await finder.find(WishlistQuery(isbn: isbn, title: title, authors: authors)) }
                    }
                    .disabled(!finder.isAvailable)
                    .accessibilityIdentifier("wishlist.finder.\(finder.id)")
                }
            }
        }
    }
}
