import LibraryStore
import SwiftUI
import UniformTypeIdentifiers

/// iPad (regular width) gets a sidebar; iPhone and compact iPad windows keep the tabs.
struct AdaptiveRootView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if sizeClass == .regular {
                SidebarRootView()
            } else {
                MainTabView()
            }
        }
        .onChange(of: sizeClass, initial: true) { _, size in app.navigator.usesTabs = size != .regular }
    }
}

/// The iPad layout: a sidebar with Library, Recently Added, Needs Attention, Wishlist, Uploads,
/// the shelves inline (drop books on a shelf to add them) and Settings; the detail column shows
/// the chosen place with its own navigation stack. Book files dropped anywhere are uploaded.
struct SidebarRootView: View {
    @Environment(AppModel.self) private var app
    @State private var visits: RecentlyAddedVisits?
    @State private var newBooks = LiveQuery(0)
    @State private var wanted = LiveQuery(0)
    @State private var shelves = LiveQuery<[ShelfSummary]>([])
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var dropTargeted = false
    @State private var creatingShelf = false

    var body: some View {
        @Bindable var navigator = app.navigator
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: Binding<AppNavigator.Destination?>(
                get: { navigator.destination },
                set: { if let new = $0 { navigator.open(new) } }
            )) {
                Section {
                    row("Library", "books.vertical", .library, id: "sidebar.library")
                    row("Recently Added", "clock", .recentlyAdded, id: "sidebar.recentlyAdded", badge: newBooks.value)
                    row("Needs Attention", "wand.and.stars", .attention, id: "sidebar.attention")
                    row("Wishlist", "star", .wishlist, id: "sidebar.wishlist", badge: wanted.value)
                    row("Uploads", "arrow.up.doc", .uploads, id: "sidebar.uploads")
                    #if SHELFMARK
                    if app.shelfmark.isConfigured {
                        row("Find Book", "magnifyingglass", .shelfmark, id: "sidebar.shelfmark",
                            badge: app.shelfmark.downloads.activeCount)
                    }
                    #endif
                }
                Section {
                    let regular = shelves.value.filter { $0.kind == .regular }
                    let magic = shelves.value.filter { $0.kind == .magic }
                    ForEach(regular) { shelf in
                        SidebarShelfRow(shelf: shelf)
                            .tag(AppNavigator.Destination.shelf(shelf.id))
                    }
                    ForEach(magic) { shelf in
                        Label {
                            Text(shelf.name)
                        } icon: {
                            Text(shelf.icon ?? "✨")
                        }
                        .tag(AppNavigator.Destination.shelf(shelf.id))
                        .accessibilityIdentifier("sidebar.magicShelf")
                    }
                    row("Manage Shelves", "square.stack", .shelves, id: "sidebar.shelves")
                } header: {
                    HStack {
                        Text("Shelves")
                        Spacer()
                        Button {
                            creatingShelf = true
                        } label: {
                            Label("New Shelf", systemImage: "plus")
                                .labelStyle(.iconOnly)
                        }
                        .disabled(app.shelfEditor == nil || app.writeBlockReason != nil)
                        .accessibilityIdentifier("sidebar.newShelf")
                    }
                }
                Section {
                    if app.serverInfo?.permissions.isAdmin == true {
                        row("Server Administration", "server.rack", .admin, id: "sidebar.admin")
                    }
                    row("Settings", "gear", .settings, id: "sidebar.settings")
                }
            }
            .navigationTitle("Colophon")
            .accessibilityIdentifier("sidebar")
        } detail: {
            // One stack for every place (their own stacks are switched off here).
            NavigationStack {
                detail(navigator.destination)
            }
            .id(DetailKey(destination: navigator.destination, request: navigator.requestID))
        }
        .background { KeyboardShortcuts() }
        .environment(visits)
        .environment(\.coverLoader, app.covers)
        .libraryActionPresentation(app.actions)
        .bulkJobPresentation()
        #if SHELFMARK
        .shelfmarkNotices()
        #endif
        .onDrop(of: BookFileTypes.all, delegate: FileDropDelegate(uploads: app.uploads, targeted: $dropTargeted))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 4, dash: [10, 6]))
                    .overlay(alignment: .top) {
                        Label("Drop to upload to the library", systemImage: "arrow.up.doc")
                            .padding(10)
                            .background(.regularMaterial, in: .capsule)
                            .padding(.top, 24)
                    }
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $creatingShelf) {
            ShelfFormSheet(mode: .create)
        }
        .onAppear {
            if visits == nil { visits = RecentlyAddedVisits(preferences: app.preferences) }
            if navigator.destination == .recentlyAdded { visits?.beginVisit() }
        }
        .onChange(of: navigator.destination) { _, destination in
            if destination == .recentlyAdded { visits?.beginVisit() }
        }
        .task(id: visits?.lastVisit) {
            guard let since = visits?.lastVisit else { return }
            await newBooks.follow(app.store.observeBookCount(addedAfter: since))
        }
        .task { await wanted.follow(app.store.observeWantedCount()) }
        .task { await shelves.follow(app.store.observeShelves()) }
        .task { await app.loadShelfOptions() }
    }

    private struct DetailKey: Hashable {
        var destination: AppNavigator.Destination
        var request: Int
    }

    /// A sidebar place. The badge goes on before the tag: a badge applied to a tagged row hides
    /// the tag from the list's selection.
    private func row(_ title: String, _ image: String, _ destination: AppNavigator.Destination, id: String, badge: Int = 0) -> some View {
        Label(title, systemImage: image)
            .badge(badge)
            .tag(destination)
            .accessibilityIdentifier(id)
    }

    @ViewBuilder private func detail(_ destination: AppNavigator.Destination) -> some View {
        switch destination {
        case .library:
            LibraryView(embedsStack: false)
        case .recentlyAdded:
            RecentlyAddedView().browseDestinations().pendingBook(.library)
        case .attention:
            NeedsAttentionView().browseDestinations().pendingBook(.settings)
        case .shelves:
            ShelvesView().browseDestinations().pendingBook(.library)
        case .shelf(let id):
            if let shelf = shelves.value.first(where: { $0.id == id }) {
                ShelfBooksScreen(shelf: shelf).browseDestinations().pendingBook(.library)
            } else {
                ContentUnavailableView("Shelf Not Found", systemImage: "square.stack",
                                       description: Text("This shelf is no longer on the server."))
            }
        case .wishlist:
            WishlistList().browseDestinations().pendingBook(.settings)
        case .uploads:
            UploadsScreen()
        case .admin:
            if let admin = app.makeAdminModel() {
                AdminView(model: admin)
            }
        case .settings:
            SettingsView(embedsStack: false)
        #if SHELFMARK
        case .shelfmark:
            if app.shelfmark.isConfigured {
                ShelfmarkHomeView()
            } else {
                ContentUnavailableView("Not Connected", systemImage: "magnifyingglass.circle",
                                       description: Text("Connect a server in Settings."))
            }
        #endif
        }
    }
}

/// Hardware-keyboard shortcuts for the sidebar places and Sync Now (hold ⌘ to list them).
/// View-level shortcuts: menu `Commands` did not respond on iPadOS 27 in testing.
private struct KeyboardShortcuts: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            go("Library", .library, "1")
            go("Recently Added", .recentlyAdded, "2")
            go("Needs Attention", .attention, "3")
            go("Shelves", .shelves, "4")
            go("Wishlist", .wishlist, "5")
            go("Uploads", .uploads, "6")
            #if SHELFMARK
            if app.shelfmark.isConfigured {
                go("Find Book", .shelfmark, "7")
            }
            #endif
            go("Settings", .settings, ",")
            Button("Sync Now") { if !app.isSyncing { app.refresh() } }
                .keyboardShortcut("r")
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func go(_ title: String, _ destination: AppNavigator.Destination, _ key: KeyEquivalent) -> some View {
        Button(title) { app.navigator.open(destination) }
            .keyboardShortcut(key)
    }
}

/// A regular shelf in the sidebar: a drop target for books dragged from any list.
private struct SidebarShelfRow: View {
    let shelf: ShelfSummary
    @Environment(AppModel.self) private var app
    @State private var targeted = false

    private var acceptsDrops: Bool { app.mayModify(shelf) && app.writeBlockReason == nil && app.actions != nil }

    var body: some View {
        Label(shelf.name, systemImage: shelf.isPublic ? "person.2" : "square.stack")
            .badge(shelf.bookCount)
            .accessibilityIdentifier("sidebar.shelf")
            .listRowBackground(targeted ? Color.accentColor.opacity(0.25) : nil)
            .dropDestination(for: BookDragItem.self) { items, _ in
                guard acceptsDrops, let actions = app.actions else { return false }
                for item in items {
                    actions.add(bookID: item.id, title: item.title, to: shelf, offerUndo: items.count == 1)
                }
                if items.count > 1 { actions.show("Adding \(items.count) books to “\(shelf.name)”.") }
                return true
            } isTargeted: { targeted = $0 && acceptsDrops }
    }
}

/// Accepts book files, not books dragged within the app (whose plain-text form, the title,
/// would otherwise count as a text file), and always clears the highlight.
private struct FileDropDelegate: DropDelegate {
    let uploads: UploadCenter
    @Binding var targeted: Bool

    private func isFileDrop(_ info: DropInfo) -> Bool {
        !info.hasItemsConforming(to: [.colophonBook]) && info.hasItemsConforming(to: BookFileTypes.all)
    }

    func validateDrop(info: DropInfo) -> Bool { isFileDrop(info) }
    func dropEntered(info: DropInfo) { targeted = isFileDrop(info) }
    func dropExited(info: DropInfo) { targeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        isFileDrop(info) ? DropProposal(operation: .copy) : DropProposal(operation: .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        guard isFileDrop(info) else { return false }
        return MainActor.assumeIsolated { FileDrop.upload(info.itemProviders(for: BookFileTypes.all), to: uploads) }
    }
}

/// Book files dropped on the app (from Files or another app) become uploads.
@MainActor
enum FileDrop {
    static func upload(_ providers: [NSItemProvider], to uploads: UploadCenter) -> Bool {
        let accepted = providers.compactMap { provider -> (NSItemProvider, UTType)? in
            guard let type = BookFileTypes.all.first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) else { return nil }
            return (provider, type)
        }
        guard !accepted.isEmpty else { return false }
        for (provider, type) in accepted {
            let suggested = provider.suggestedName
            // The file only exists during the callback: copy it to our own temporary folder.
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else { return }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)", isDirectory: true)
                var name = suggested ?? url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "") : url.pathExtension
                if !ext.isEmpty, !name.lowercased().hasSuffix("." + ext.lowercased()) {
                    name += "." + ext
                }
                let copy = folder.appendingPathComponent(name)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: copy)
                } catch {
                    return
                }
                Task { @MainActor in
                    uploads.add([copy])
                    try? FileManager.default.removeItem(at: folder)
                }
            }
        }
        return true
    }
}

extension View {
    /// Opens `AppNavigator.pendingBook` on this navigation stack (deep links, Spotlight,
    /// intents) when the stack belongs to the tab being shown.
    func pendingBook(_ tab: AppNavigator.Tab) -> some View {
        modifier(PendingBookModifier(tab: tab))
    }
}

private struct PendingBookModifier: ViewModifier {
    let tab: AppNavigator.Tab
    @Environment(AppModel.self) private var app
    @State private var shown: Int?

    func body(content: Content) -> some View {
        content
            .navigationDestination(item: $shown) { id in BookDetailScreen(bookID: id) }
            .onChange(of: app.navigator.pendingBook, initial: true) { _, id in
                guard let id, app.navigator.tab == tab else { return }
                shown = id
                app.navigator.pendingBook = nil
            }
    }
}

extension View {
    /// On iPhone, the places that live under Settings (Needs Attention, the Wishlist, Uploads,
    /// administration and, without its own tab, Find Book) are pushed onto its stack when the
    /// navigator asks for them. The Library tab does the same for Recently Added and shelves
    /// with its navigation path (`LibraryView`).
    func pushesPlaces(_ places: [AppNavigator.Destination]) -> some View {
        modifier(PlacePusher(places: places))
    }
}

private struct PlacePusher: ViewModifier {
    let places: [AppNavigator.Destination]
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var pushed: AppNavigator.Destination?
    /// Whether the pushed place is on screen. A second tap on the tab pops the stack to its
    /// root but leaves `pushed` set, and a place asked for after that would not be shown.
    @State private var pushedIsVisible = false
    @State private var pendingPush: Task<Void, Never>?

    /// Pushes `destination`. When the item is set but its place is not showing (popped by the
    /// tab, or under something pushed over it), the item is cleared first.
    private func push(_ destination: AppNavigator.Destination) {
        pendingPush?.cancel()
        guard pushed != nil, !pushedIsVisible else {
            pushed = destination
            return
        }
        pushed = nil
        pendingPush = Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            pushed = destination
        }
    }

    func body(content: Content) -> some View {
        content
            .navigationDestination(item: $pushed) { destination in
                Group {
                switch destination {
                case .attention:
                    NeedsAttentionView()
                case .wishlist:
                    WishlistList()
                case .uploads:
                    UploadsScreen()
                case .admin:
                    if let admin = app.makeAdminModel() { AdminView(model: admin) }
                #if SHELFMARK
                case .shelfmark:
                    if app.shelfmark.isConfigured { ShelfmarkHomeView() }
                #endif
                default:
                    EmptyView()
                }
                }
                .onAppear { pushedIsVisible = true }
                .onDisappear { pushedIsVisible = false }
            }
            .onChange(of: app.navigator.requestID, initial: true) {
                // The sidebar shows these places itself.
                guard sizeClass != .regular else { return }
                let destination = app.navigator.destination
                #if SHELFMARK
                // Find Book has its own tab; it is pushed here only without one.
                if destination == .shelfmark, app.navigator.tab != .settings { return }
                #endif
                if places.contains(destination) { push(destination) }
            }
    }
}
