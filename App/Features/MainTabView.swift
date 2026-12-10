import SwiftUI

/// The signed-in app: Library, Find Book (with a Shelfmark connection, unless switched off in
/// Settings) and Settings. Recently Added and Shelves are opened from the Library's Filters.
/// The selected tab follows `AppNavigator` (keyboard commands, deep links).
struct MainTabView: View {
    typealias Tab = AppNavigator.Tab

    @Environment(AppModel.self) private var app
    @State private var visits: RecentlyAddedVisits?

    var body: some View {
        @Bindable var navigator = app.navigator
        @Bindable var app = app
        TabView(selection: $navigator.tab) {
            SwiftUI.Tab("Library", systemImage: "books.vertical", value: Tab.library) {
                LibraryView()
            }
            .accessibilityIdentifier("tab.library")
            #if SHELFMARK
            if app.shelfmark.showsFindBookTab {
                SwiftUI.Tab("Find Book", systemImage: "magnifyingglass", value: Tab.findBook) {
                    FindBookTab()
                }
                .badge(app.shelfmark.downloads.activeCount)
            }
            #endif
            SwiftUI.Tab("Settings", systemImage: "gear", value: Tab.settings) {
                SettingsView()
            }
        }
        .environment(visits)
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
            if navigator.destination == .recentlyAdded { visits?.beginVisit() }
        }
        // Every request for Recently Added is a visit (it is asked for again after going back).
        .onChange(of: navigator.requestID) {
            if navigator.destination == .recentlyAdded { visits?.beginVisit() }
        }
    }
}
