import SwiftUI

/// Tab skeleton. Library is a Phase 1 placeholder; Recently Added and Shelves are filled in Phase 2/3.
struct MainTabView: View {
    enum Tab: Hashable {
        case library, recentlyAdded, shelves, settings
    }

    @State private var selection: Tab = .library

    var body: some View {
        TabView(selection: $selection) {
            SwiftUI.Tab("Library", systemImage: "books.vertical", value: Tab.library) {
                LibraryPlaceholderView()
            }
            SwiftUI.Tab("Recently Added", systemImage: "clock", value: Tab.recentlyAdded) {
                RecentlyAddedPlaceholderView()
            }
            SwiftUI.Tab("Shelves", systemImage: "square.stack", value: Tab.shelves) {
                ShelvesPlaceholderView()
            }
            SwiftUI.Tab("Settings", systemImage: "gear", value: Tab.settings) {
                SettingsView()
            }
        }
    }
}
