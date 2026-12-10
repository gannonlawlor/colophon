import SwiftUI

/// The signed-in app on iPhone: Library and Settings, with Recently Added and Shelves between
/// them when switched on in Settings (otherwise both are opened from the Library's Filters).
/// The selected tab follows `AppNavigator` (keyboard commands, deep links), and a sideways
/// swipe on a tab's first screen moves to the tab beside it.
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
            if navigator.showsRecentlyAddedTab {
                SwiftUI.Tab("Recently Added", systemImage: "clock", value: Tab.recentlyAdded) {
                    TabStack(tab: .recentlyAdded) { RecentlyAddedView() }
                }
                .badge(newBooks.value)
            }
            if navigator.showsShelvesTab {
                SwiftUI.Tab("Shelves", systemImage: "square.stack", value: Tab.shelves) {
                    TabStack(tab: .shelves) { ShelvesView() }
                }
            }
            SwiftUI.Tab("Settings", systemImage: "gear", value: Tab.settings) {
                SettingsView()
            }
        }
        .tabSwipe { offset in navigator.selectAdjacentTab(offset) }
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
        // The tab's badge counts books added since the last visit; restarts when a visit begins.
        .task(id: visits?.lastVisit) {
            guard let since = visits?.lastVisit else { return }
            await newBooks.follow(app.store.observeBookCount(addedAfter: since))
        }
    }
}
