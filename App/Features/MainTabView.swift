import SwiftUI

/// The signed-in app: Library, Recently Added, Shelves, Wishlist, Settings.
/// The selected tab follows `AppNavigator` (keyboard commands, deep links).
struct MainTabView: View {
    typealias Tab = AppNavigator.Tab

    @Environment(AppModel.self) private var app
    @State private var visits: RecentlyAddedVisits?
    @State private var newBooks = LiveQuery(0)

    var body: some View {
        @Bindable var navigator = app.navigator
        @Bindable var app = app
        TabView(selection: $navigator.tab) {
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
        #if SHELFMARK
        .shelfmarkNotices()
        #endif
        .sheet(isPresented: $app.needsWebSignIn) {
            if let configuration = app.webSignInConfiguration {
                BrowserSignInSheet(
                    model: BrowserSignInModel(configuration: configuration, app: app, reuseSession: true),
                    title: "Sign In Again",
                    explanation: app.webSignInMessage
                        ?? "The server ended the session. Sign in on the page below to continue; your library stays available meanwhile."
                ) { result in
                    Task { await app.renewWebSession(result) }
                }
            }
        }
        .onAppear {
            if visits == nil { visits = RecentlyAddedVisits(preferences: app.preferences) }
        }
        .onChange(of: navigator.tab) { _, tab in
            if tab == .recentlyAdded { visits?.beginVisit() }
        }
        // The badge counts books added since the last visit; restarts when a visit begins.
        .task(id: visits?.lastVisit) {
            guard let since = visits?.lastVisit else { return }
            await newBooks.follow(app.store.observeBookCount(addedAfter: since))
        }
    }
}
