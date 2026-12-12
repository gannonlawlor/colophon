import SwiftUI

/// The signed-in app on iPhone: Home, Library, Search and Settings. Recently Added and Shelves
/// open from Home's sections. The selected tab follows `AppNavigator` (keyboard commands, deep
/// links), and a sideways swipe on a tab's first screen moves to the tab beside it.
struct MainTabView: View {
    typealias Tab = AppNavigator.Tab

    @Environment(AppModel.self) private var app
    @State private var visits: RecentlyAddedVisits?

    var body: some View {
        @Bindable var navigator = app.navigator
        @Bindable var app = app
        TabView(selection: $navigator.tab) {
            SwiftUI.Tab("Home", systemImage: "house", value: Tab.home) {
                TabStack(tab: .home) { HomeView() }
            }
            SwiftUI.Tab("Library", systemImage: "books.vertical", value: Tab.library) {
                LibraryView()
            }
            // An ordinary tab, not `role: .search`: the system moves a search tab to the end
            // of the bar whatever its place here (iOS 27 shows it inline there).
            SwiftUI.Tab("Search", systemImage: "magnifyingglass", value: Tab.search) {
                SearchView()
            }
            SwiftUI.Tab("Settings", systemImage: "gear", value: Tab.settings) {
                SettingsView()
            }
        }
        .tabSwipe(canSwipe: { navigator.canSelectAdjacentTab($0) }) { offset in navigator.selectAdjacentTab(offset) }
        .environment(visits)
        .environment(\.coverLoader, app.covers)
        .libraryActionPresentation(app.actions)
        .bulkJobPresentation()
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
