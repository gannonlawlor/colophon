#if SHELFMARK
import Foundation
import LibraryStore

/// Wiring between the app and the Shelfmark center (Shelfmark builds only).
extension AppModel {
    func makeShelfmarkCenter() -> ShelfmarkCenter {
        let store = self.store
        let attention = self.attention
        let bridge = LiveShelfmarkLibraryBridge(
            sync: { [weak self] in await self?.syncNow() },
            store: store,
            attentionRules: { await MainActor.run { attention.enabledRules } }
        )
        let center = ShelfmarkCenter(store: dependencies.shelfmarkConnections, makeTransport: dependencies.makeShelfmarkTransport,
                                     navigator: navigator, defaults: dependencies.preferences, bridge: bridge,
                                     clock: dependencies.shelfmarkClock)
        let accounts = dependencies.accountStore
        center.libraryCredentials = {
            // Only a library account with a password can be reused ("My Library Sign-In").
            guard let account = try? accounts.load(), !account.password.isEmpty else { return nil }
            return account.credentials
        }
        #if DEBUG
        // The UI-test stub server's "downloads" are books already in the test library.
        if ShelfmarkStubServer.isActive {
            center.handoff.requiresNewArrival = false
            center.handoff.schedule = ShelfmarkImportSchedule(firstCheck: 2, multiplier: 1.5, maximumInterval: 5, giveUpAfter: 20)
        }
        #endif
        return center
    }

    /// Restores the stored connection and registers the wishlist finder.
    func startShelfmark() {
        shelfmark.start()
        updateShelfmarkFinder()
    }

    /// Called after the connection is added or removed.
    func updateShelfmarkFinder() {
        if shelfmark.isConfigured {
            WishlistFinders.shared.register(ShelfmarkWishlistFinder(center: shelfmark))
        } else {
            WishlistFinders.shared.unregister(id: ShelfmarkWishlistFinder.finderID)
        }
    }

    func removeShelfmark() async {
        await shelfmark.remove()
        updateShelfmarkFinder()
    }

    /// The scene became active or inactive: polling runs only in the foreground.
    func shelfmarkForeground(_ active: Bool) {
        shelfmark.downloads.setForeground(active)
        shelfmark.handoff.setForeground(active)
    }

    /// `colophon://shelfmark…` links. Returns whether the link was handled.
    func openShelfmark(_ link: DeepLink) -> Bool {
        guard case .shelfmarkSearch(let query) = link else { return false }
        guard shelfmark.isConfigured else {
            navigator.open(.settings)
            return true
        }
        shelfmark.openSearch(query.map { ShelfmarkSearchRequest(text: $0) })
        return true
    }
}

/// "Find in Shelfmark" on wishlist items and scan results.
@MainActor
struct ShelfmarkWishlistFinder: WishlistFinder {
    static let finderID = "shelfmark"
    let center: ShelfmarkCenter

    var id: String { Self.finderID }
    var title: String { "Find in Shelfmark" }
    var systemImage: String { "magnifyingglass.circle" }
    var isAvailable: Bool { center.isConfigured }

    func find(_ query: WishlistQuery) async {
        center.openSearch(.wanted(isbn: query.isbn?.isbn13, title: query.title, authors: query.authors))
    }
}
#endif
