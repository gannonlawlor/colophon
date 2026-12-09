import SwiftUI

/// The signed-in app: Library, Recently Added, Shelves, Wishlist, Settings.
struct MainTabView: View {
    enum Tab: Hashable {
        case library, recentlyAdded, shelves, wishlist, settings
    }

    @Environment(AppModel.self) private var app
    @State private var selection: Tab = .library
    @State private var visits: RecentlyAddedVisits?
    @State private var newBooks = LiveQuery(0)

    var body: some View {
        TabView(selection: $selection) {
            SwiftUI.Tab("Library", systemImage: "books.vertical", value: Tab.library) {
                LibraryView()
            }
            .accessibilityIdentifier("tab.library")
            SwiftUI.Tab("Recently Added", systemImage: "clock", value: Tab.recentlyAdded) {
                if let visits {
                    RecentlyAddedView(visits: visits)
                }
            }
            .badge(newBooks.value)
            SwiftUI.Tab("Shelves", systemImage: "square.stack", value: Tab.shelves) {
                ShelvesView()
            }
            SwiftUI.Tab("Wishlist", systemImage: "star", value: Tab.wishlist) {
                WishlistView()
            }
            SwiftUI.Tab("Settings", systemImage: "gear", value: Tab.settings) {
                SettingsView()
            }
        }
        .environment(\.coverLoader, app.covers)
        .libraryActionPresentation(app.actions)
        .bulkJobPresentation()
        .onAppear {
            if visits == nil { visits = RecentlyAddedVisits(preferences: app.preferences) }
        }
        .onChange(of: selection) { _, tab in
            if tab == .recentlyAdded { visits?.beginVisit() }
        }
        // The badge counts books added since the last visit; restarts when a visit begins.
        .task(id: visits?.lastVisit) {
            guard let since = visits?.lastVisit else { return }
            await newBooks.follow(app.store.observeBookCount(addedAfter: since))
        }
    }
}
