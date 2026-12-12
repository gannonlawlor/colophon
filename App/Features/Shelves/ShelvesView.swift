import CWAClient
import LibraryStore
import Observation
import SwiftUI

/// The shelf list: regular shelves with counts from the index, and magic shelves, whose contents
/// the server computes and the app fetches when one is opened. Pushed on the Library tab on
/// iPhone, a sidebar place on iPad; both provide the navigation stack.
struct ShelvesView: View {
    @Environment(AppModel.self) private var app
    @State private var shelves = LiveQuery<[ShelfSummary]>([])
    @State private var showsCreate = false
    @State private var renaming: ShelfSummary?
    @State private var deleting: ShelfSummary?

    var body: some View {
        Group {
            List {
                let regular = shelves.value.filter { $0.kind == .regular }
                let magic = shelves.value.filter { $0.kind == .magic }
                if !regular.isEmpty {
                    Section("Shelves") {
                        ForEach(regular) { shelf in
                            NavigationLink(value: BrowseRoute.shelf(shelf)) {
                                ShelfRow(shelf: shelf)
                            }
                            .accessibilityIdentifier("shelf.row")
                            .swipeActions(edge: .trailing) {
                                if app.mayModify(shelf), app.writeBlockReason == nil {
                                    Button(role: .destructive) { deleting = shelf } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                    .accessibilityIdentifier("shelf.delete")
                                    Button { renaming = shelf } label: {
                                        Label("Rename", systemImage: "pencil")
                                    }
                                    .tint(.blue)
                                    .accessibilityIdentifier("shelf.rename")
                                }
                            }
                            .contextMenu {
                                if let reason = app.writeBlockReason {
                                    Text(reason)
                                } else if app.mayModify(shelf) {
                                    Button { renaming = shelf } label: { Label("Rename…", systemImage: "pencil") }
                                    Button(role: .destructive) { deleting = shelf } label: { Label("Delete…", systemImage: "trash") }
                                } else {
                                    Text("Changing public shelves needs the shelf-editing permission on the server.")
                                }
                            }
                        }
                    }
                }
                if !magic.isEmpty {
                    Section {
                        ForEach(magic) { shelf in
                            NavigationLink(value: BrowseRoute.shelf(shelf)) {
                                ShelfRow(shelf: shelf)
                            }
                            .accessibilityIdentifier("shelf.magicRow")
                        }
                    } header: {
                        Text("Magic Shelves")
                    } footer: {
                        Text("Magic shelves are rules on the server. Their books load from the server when you open one.")
                    }
                }
            }
            .overlay {
                if shelves.hasReceived, shelves.value.isEmpty {
                    ContentUnavailableView("No Shelves", systemImage: "square.stack",
                                           description: Text("Shelves you create on the server, and public shelves, appear here after a sync."))
                }
            }
            .refreshable { await app.syncNow() }
            .serverStatusBanner()
            .navigationTitle("Shelves")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsCreate = true
                    } label: {
                        Label("New Shelf", systemImage: "plus")
                    }
                    .disabled(app.shelfEditor == nil || app.writeBlockReason != nil)
                    .accessibilityIdentifier("shelves.new")
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                }
            }
            .sheet(isPresented: $showsCreate) {
                ShelfFormSheet(mode: .create)
            }
            .sheet(item: $renaming) { shelf in
                ShelfFormSheet(mode: .rename(shelf))
            }
            .confirmationDialog(
                deleting.map { "Delete “\($0.name)”?" } ?? "",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible,
                presenting: deleting
            ) { shelf in
                Button("Delete Shelf", role: .destructive) { delete(shelf) }
                    .accessibilityIdentifier("shelf.confirmDelete")
            } message: { shelf in
                switch shelf.bookCount {
                case 0: Text("The shelf is removed from the server for everyone who can see it. It holds no books.")
                case 1: Text("The shelf is removed from the server for everyone who can see it. Its book stays in the library.")
                default: Text("The shelf is removed from the server for everyone who can see it. Its \(shelf.bookCount) books stay in the library.")
                }
            }
            .task { await shelves.follow(app.store.observeShelves()) }
            .task { await app.loadShelfOptions() }
        }
    }

    private func delete(_ shelf: ShelfSummary) {
        guard let editor = app.shelfEditor else { return }
        Task {
            do {
                try await editor.delete(shelf)
                app.actions?.show("Deleted the shelf “\(shelf.name)”.")
                if app.send.koboShelves?.contains(where: { $0.serverID == shelf.serverID }) == true { app.send.koboShelvesChanged() }
            } catch {
                app.actions?.showError("Couldn’t delete “\(shelf.name)”. \(LibraryActions.shelfMessage(for: error))")
            }
        }
    }
}

private struct ShelfRow: View {
    let shelf: ShelfSummary

    var body: some View {
        HStack(spacing: 12) {
            if shelf.kind == .magic {
                Text(shelf.icon ?? "✨")
                    .frame(width: 28)
                    .accessibilityHidden(true)
            } else if FavoritesShelf.isMatch(shelf) {
                Image(systemName: "heart.fill")
                    .foregroundStyle(.pink)
                    .frame(width: 28)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: shelf.isPublic ? "person.2" : "square.stack")
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.name)
                if shelf.kind == .magic {
                    Text("\(Image(systemName: "sparkles")) Magic shelf")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if shelf.isPublic {
                    Text("Public").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if shelf.kind == .regular {
                Text(shelf.bookCount.formatted())
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        switch shelf.kind {
        case .magic: "\(shelf.name), magic shelf"
        case .regular: "\(shelf.name)\(shelf.isPublic ? ", public" : ""), \(shelf.bookCount) \(shelf.bookCount == 1 ? "book" : "books")"
        }
    }
}

/// A shelf's books with the shared collection screen. Regular shelves read the index; magic
/// shelves fetch their book ids from the server first.
struct ShelfBooksScreen: View {
    let shelf: ShelfSummary

    var body: some View {
        switch shelf.kind {
        case .regular:
            CollectionScreen(
                title: shelf.name,
                makeModel: { app in
                    var base = BookFilter()
                    base.shelfID = shelf.id
                    return LibraryViewModel(store: app.store, preferences: app.preferences, base: base, persistsSort: false)
                }
            )
            .environment(\.shelfContext, shelf)
        case .magic:
            MagicShelfScreen(shelf: shelf)
        }
    }
}

/// Loads a magic shelf's contents from the server (they are not synced).
@MainActor
@Observable
final class MagicShelfModel {
    enum State: Equatable {
        case loading
        case loaded(Set<Int>)
        case failed(String)
    }

    private(set) var state: State = .loading
    private let shelf: ShelfSummary
    private let fetch: @Sendable () async throws -> [Int]

    init(shelf: ShelfSummary, fetch: @escaping @Sendable () async throws -> [Int]) {
        self.shelf = shelf
        self.fetch = fetch
    }

    /// The live fetch: OPDS magic-shelf feed, mapped to stored book ids.
    static func liveFetch(shelf: ShelfSummary, client: CWAClient, store: LibraryStore) -> @Sendable () async throws -> [Int] {
        {
            let remote = RemoteShelf(id: shelf.serverID, kind: .magic, name: shelf.name, isPublic: shelf.isPublic, icon: shelf.icon)
            let entries = try await client.shelfBooks(remote)
            let byUUID = try store.bookIDsByUUID()
            return entries.compactMap { $0.bookID ?? byUUID[$0.uuid] }
        }
    }

    func load() async {
        state = .loading
        do {
            state = .loaded(Set(try await fetch()))
        } catch is CancellationError {
        } catch {
            state = .failed(AppModel.message(for: error))
        }
    }
}

private struct MagicShelfScreen: View {
    let shelf: ShelfSummary
    @Environment(AppModel.self) private var app
    @State private var model: MagicShelfModel?

    var body: some View {
        Group {
            switch model?.state ?? .loading {
            case .loading:
                ProgressView("Loading from the server…")
                    .accessibilityIdentifier("magic.loading")
            case .failed(let message):
                ContentUnavailableView {
                    Label("Contents Not Available", systemImage: "sparkles")
                } description: {
                    Text("Magic shelf contents come from the server and are not stored on this device. \(message)")
                } actions: {
                    Button("Try Again") { Task { await model?.load() } }
                }
                .accessibilityIdentifier("magic.failed")
            case .loaded(let ids):
                CollectionScreen(
                    title: shelf.name,
                    makeModel: { app in
                        var base = BookFilter()
                        base.bookIDs = ids
                        return LibraryViewModel(store: app.store, preferences: app.preferences, base: base, persistsSort: false)
                    },
                    note: "Magic shelf: loaded from the server just now."
                )
            }
        }
        .navigationTitle(shelf.name)
        .task {
            if model == nil {
                guard let client = app.session?.client else {
                    let unavailable = MagicShelfModel(shelf: shelf) { throw CWAError.unauthorized(.noCredentials) }
                    model = unavailable
                    await unavailable.load()
                    return
                }
                let created = MagicShelfModel(shelf: shelf, fetch: MagicShelfModel.liveFetch(shelf: shelf, client: client, store: app.store))
                model = created
                await created.load()
            }
        }
    }
}
