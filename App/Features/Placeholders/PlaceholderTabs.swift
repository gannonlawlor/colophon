import LibraryStore
import SwiftUI

/// Phase 2 builds the real Recently Added tab (grouped by day, badges, missing-field hints).
struct RecentlyAddedPlaceholderView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView("Recently Added", systemImage: "clock",
                                   description: Text("Coming in the browsing update."))
                .navigationTitle("Recently Added")
        }
    }
}

/// Phase 3 builds the real Shelves tab; for now it lists what the shelves sync stored.
struct ShelvesPlaceholderView: View {
    @Environment(AppModel.self) private var app
    @State private var shelves = LiveQuery<[ShelfSummary]>([])

    var body: some View {
        NavigationStack {
            List(shelves.value) { shelf in
                LabeledContent {
                    Text(shelf.kind == .magic ? "magic" : "\(shelf.bookCount)")
                } label: {
                    Text([shelf.icon, shelf.name].compactMap { $0 }.joined(separator: " "))
                }
            }
            .overlay {
                if shelves.value.isEmpty {
                    ContentUnavailableView("No Shelves", systemImage: "square.stack")
                }
            }
            .navigationTitle("Shelves")
            .task { await shelves.follow(app.store.observeShelves()) }
        }
    }
}
