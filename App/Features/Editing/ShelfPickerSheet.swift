import LibraryStore
import SwiftUI

/// Which shelves a book is on, with checkmarks to add or remove it. Only shelves this account
/// may change are offered; magic shelves are rules and never listed.
struct ShelfPickerSheet: View {
    let bookID: Int
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var shelves = LiveQuery<[ShelfSummary]>([])
    @State private var detail = LiveQuery<BookDetail?>(nil)
    @State private var search = ""
    @State private var showsCreate = false

    var body: some View {
        NavigationStack {
            List {
                let editable = shelves.value.filter { app.mayModify($0) }
                let matching = editable.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
                let onShelves = Set(detail.value?.shelves.map(\.serverID) ?? [])
                Section {
                    ForEach(matching) { shelf in
                        let isOn = onShelves.contains(shelf.serverID)
                        let busy = app.actions?.inFlight.contains("shelf-\(shelf.serverID)-\(bookID)") == true
                        Button {
                            toggle(shelf, isOn: isOn)
                        } label: {
                            HStack {
                                Label {
                                    Text(shelf.name).foregroundStyle(Color.primary)
                                } icon: {
                                    Image(systemName: FavoritesShelf.isMatch(shelf) ? "heart.fill" : (shelf.isPublic ? "person.2" : "square.stack"))
                                        .foregroundStyle(FavoritesShelf.isMatch(shelf) ? Color.pink : Color.secondary)
                                }
                                Spacer()
                                if busy {
                                    ProgressView()
                                } else if isOn {
                                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .disabled(busy)
                        .accessibilityLabel(shelf.name)
                        .accessibilityValue(isOn ? "On this shelf" : "Not on this shelf")
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .accessibilityIdentifier("shelfPicker.row")
                    }
                } footer: {
                    let hidden = shelves.value.filter { $0.kind == .regular && !app.mayModify($0) }.count
                    if hidden > 0 {
                        Text("\(hidden) public \(hidden == 1 ? "shelf is" : "shelves are") not listed: changing public shelves needs the shelf-editing permission on the server.")
                    }
                }
                Section {
                    Button {
                        showsCreate = true
                    } label: {
                        Label("New Shelf…", systemImage: "plus")
                    }
                    .accessibilityIdentifier("shelfPicker.new")
                }
            }
            .overlay {
                if shelves.hasReceived, shelves.value.filter({ app.mayModify($0) }).isEmpty {
                    ContentUnavailableView("No Shelves", systemImage: "square.stack",
                                           description: Text("Create a shelf to collect books."))
                }
            }
            .searchable(text: $search, prompt: "Search shelves")
            .navigationTitle("Shelves")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("shelfPicker.done")
                }
            }
            .sheet(isPresented: $showsCreate) {
                ShelfFormSheet(mode: .create) { newShelfID in
                    guard let shelf = try? app.store.shelves().first(where: { $0.serverID == newShelfID && $0.kind == .regular }),
                          let title = detail.value?.item.title else { return }
                    app.actions?.add(bookID: bookID, title: title, to: shelf)
                }
            }
            .task { await shelves.follow(app.store.observeShelves()) }
            .task { await detail.follow(app.store.observeBookDetail(id: bookID)) }
            .task { await app.loadShelfOptions() }
        }
        .presentationDetents([.medium, .large])
    }

    private func toggle(_ shelf: ShelfSummary, isOn: Bool) {
        guard let actions = app.actions, let title = detail.value?.item.title else { return }
        if isOn {
            actions.remove(bookID: bookID, title: title, from: shelf)
        } else {
            actions.add(bookID: bookID, title: title, to: shelf)
        }
    }
}
