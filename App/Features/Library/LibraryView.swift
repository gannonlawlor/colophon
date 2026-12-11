import LibraryStore
import SwiftUI

/// The Library tab: the whole library with persisted layout and sort.
struct LibraryView: View {
    @Environment(AppModel.self) private var app

    /// False inside the iPad sidebar, whose detail column provides the stack.
    var embedsStack = true

    var body: some View {
        if embedsStack {
            TabStack(tab: .library) { screen }
        } else {
            screen
                .browseDestinations()
                .pendingBook()
        }
    }

    private var screen: some View {
        CollectionScreen(
            title: "Library",
            makeModel: { app in
                LibraryViewModel(store: app.store, preferences: app.preferences)
            },
            showsSyncStatus: true,
            showsPlaces: true
        )
    }
}

/// A collection opened from elsewhere (an author, series or tag), starting from its preset.
struct PresetCollectionScreen: View {
    let preset: CollectionPreset

    var body: some View {
        CollectionScreen(
            title: preset.title,
            makeModel: { app in
                let model = LibraryViewModel(store: app.store, preferences: app.preferences, filters: preset.filters, persistsSort: false)
                if !preset.filters.values(for: .series).isEmpty {
                    model.sort = .series
                }
                return model
            },
            showsSyncStatus: false
        )
    }
}

/// A searchable, sortable, filterable collection: the Library tab and every collection opened
/// from it share this screen.
struct CollectionScreen: View {
    let title: String
    let makeModel: @MainActor (AppModel) -> LibraryViewModel
    var showsSyncStatus = false
    /// The Library itself: on iPhone its Filters also lead to Recently Added and Shelves,
    /// whichever has no tab of its own.
    var showsPlaces = false
    /// Shown above the results (e.g. a magic shelf's note).
    var note: String?
    /// Extra controls above the results (e.g. the needs-attention fix button).
    var accessory: (() -> AnyView)?

    @Environment(AppModel.self) private var app
    @State private var model: LibraryViewModel?

    var body: some View {
        Group {
            if let model {
                CollectionContent(model: model, title: title, showsSyncStatus: showsSyncStatus, showsPlaces: showsPlaces,
                                  note: note, accessory: accessory)
            } else {
                Color.clear
            }
        }
        .navigationTitle(title)
        .onAppear {
            if model == nil { model = makeModel(app) }
        }
    }
}

private struct CollectionContent: View {
    @Bindable var model: LibraryViewModel
    let title: String
    let showsSyncStatus: Bool
    let showsPlaces: Bool
    let note: String?
    let accessory: (() -> AnyView)?

    @Environment(AppModel.self) private var app
    @State private var showsFilters = false
    @State private var showsAddBooks = false
    /// Why Add Books cannot upload for this account (shown instead of the sheet).
    @State private var uploadUnavailable: String?
    @State private var searchPresented = false
    @State private var totalBooks = LiveQuery(-1)

    var body: some View {
        BookCollectionView(collection: model.collection, layout: model.layout, scrollResetKey: model.collection.generation,
                           selection: model.selection) {
            header
        }
        .serverStatusBanner()
        .safeAreaInset(edge: .bottom) {
            if model.selection.isActive {
                BulkActionBar(selection: model.selection, order: model.collection.ids)
            }
        }
        .toolbar(model.selection.isActive ? .hidden : .automatic, for: .tabBar)
        .onChange(of: model.collection.ids) { _, ids in model.selection.retain(only: ids) }
        .overlay { emptyState }
        .searchable(text: $model.searchText, isPresented: $searchPresented,
                    placement: .navigationBarDrawer(displayMode: .always), prompt: "Title, author, series, tag")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .toolbar { toolbar }
        .refreshable { await app.syncNow() }
        .sheet(isPresented: $showsAddBooks) {
            AddBooksSheet()
                .presentationSizing(.form)
        }
        .alert("Uploading Isn’t Available", isPresented: Binding(get: { uploadUnavailable != nil }, set: { if !$0 { uploadUnavailable = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(uploadUnavailable ?? "")
        }
        .sheet(isPresented: $showsFilters) {
            FilterSheet(filters: $model.filters, store: app.store, resultSummary: model.resultSummary,
                        showsPlaces: showsPlaces && app.navigator.usesTabs && app.navigator.visibleTabs.count < AppNavigator.Tab.allCases.count)
                .presentationSizing(.form)
        }
        .task(id: model.collection.generation) { await model.collection.run() }
        .task { await totalBooks.follow(app.store.observeTotalBookCount()) }
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsSyncStatus {
                SyncStatusLine()
            }
            if showsPlaces, !searchPresented, model.filters.chips.isEmpty {
                ContinueReadingShelf()
            }
            if searchPresented {
                // The navigation bar hides its buttons while the search field is active; keep
                // sort and filters reachable so they compose with the search.
                HStack(spacing: 12) {
                    sortMenu
                    filterButton
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if let note {
                Label(note, systemImage: "sparkles")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let accessory {
                accessory()
            }
            if !model.filters.chips.isEmpty {
                FilterChipsBar(chips: model.filters.chips, onRemove: model.removeChip, onClearAll: model.clearFilters)
            }
            if model.collection.hasLoaded, model.resultCount > 0 {
                Text(model.resultSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("library.resultCount")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.collection.hasLoaded, model.resultCount == 0 {
            if totalBooks.value == 0 {
                ContentUnavailableView {
                    Label("No Books", systemImage: "books.vertical")
                } description: {
                    Text(app.isSyncing ? "The library is syncing." : "Books on the server appear here after a sync. Pull down to sync now.")
                }
                .accessibilityIdentifier("library.empty")
            } else if model.isSearching || !model.filters.isEmpty {
                ContentUnavailableView {
                    Label("No Results", systemImage: "magnifyingglass")
                } description: {
                    Text(model.isSearching
                         ? (model.filters.isEmpty ? "No books match “\(model.searchText)”." : "No books match “\(model.searchText)” with the current filters.")
                         : "No books match the current filters.")
                } actions: {
                    Button("Clear Search and Filters") { model.resetSearchAndFilters() }
                }
                .accessibilityIdentifier("library.noResults")
            } else {
                ContentUnavailableView("No Books Here", systemImage: "books.vertical",
                                       description: Text("Archived books are hidden; use Filters to show them."))
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if model.collection.count > 0 {
                Button(model.selection.isActive ? "Cancel" : "Select") {
                    if model.selection.isActive { model.selection.end() } else { model.selection.begin() }
                }
                .accessibilityIdentifier("library.select")
            }
        }
        ToolbarItem(placement: .topBarLeading) {
            if !model.selection.isActive {
                // Kept without the upload permission, so the reason can be found: it says why.
                let unavailable = app.unavailableReason(.upload)
                Button {
                    if let unavailable { uploadUnavailable = unavailable } else { showsAddBooks = true }
                } label: {
                    Label("Add Books", systemImage: "plus")
                }
                .disabled(unavailable == nil && app.writeBlockReason != nil)
                .accessibilityHint(unavailable == nil ? "" : "Uploading isn’t available to this account. Double-tap to hear why.")
                .accessibilityIdentifier("library.addBooks")
                .keyboardShortcut("o")
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                model.layout = model.layout == .grid ? .list : .grid
            } label: {
                Label(model.layout == .grid ? "Show as List" : "Show as Grid",
                      systemImage: model.layout == .grid ? "list.bullet" : "square.grid.2x2")
            }
            .accessibilityIdentifier("library.layoutToggle")

            sortMenu
            filterButton
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $model.sort) {
                ForEach(BookSort.allCases, id: \.self) { sort in
                    Text(sort.title).tag(sort)
                }
            }
            Picker("Order", selection: $model.ascending) {
                Text(model.sort.directionTitle(ascending: model.sort.defaultAscending)).tag(model.sort.defaultAscending)
                Text(model.sort.directionTitle(ascending: !model.sort.defaultAscending)).tag(!model.sort.defaultAscending)
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityIdentifier("library.sortMenu")
    }

    private var filterButton: some View {
        Button {
            showsFilters = true
        } label: {
            Label("Filters", systemImage: model.filters.isEmpty
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .badge(model.filters.activeCount)
        .accessibilityIdentifier("library.filters")
        .accessibilityValue(model.filters.isEmpty ? "None" : "\(model.filters.activeCount) active")
    }
}

/// Active filters as removable chips, with Clear All.
struct FilterChipsBar: View {
    let chips: [FilterChip]
    let onRemove: (FilterChip) -> Void
    let onClearAll: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    Button {
                        onRemove(chip)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: chip.systemImage)
                            Text(chip.label).lineLimit(1)
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .font(.footnote)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.tint.opacity(0.14), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove filter \(chip.label)")
                    .accessibilityIdentifier("filter.chip")
                }
                if chips.count > 1 {
                    Button("Clear All", action: onClearAll)
                        .font(.footnote.weight(.semibold))
                        .accessibilityIdentifier("filter.clearAll")
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }
}

/// "Updated 5 minutes ago" / "Syncing…" / a failure with its reason and Retry.
struct SyncStatusLine: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        switch app.syncActivity {
        case .running(let progress):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(SyncStatusText.describe(.running(progress)))
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("sync.status")
        // While the server is unavailable the banner already says so (with its own Retry).
        case .failed(let message) where app.reachability.availability == .available:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Sync failed: \(message)")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("Retry") { Task { await app.syncNow() } }
                    .buttonStyle(.borderless)
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("sync.retry")
            }
            .font(.footnote)
            .accessibilityIdentifier("sync.status")
        case .idle, .failed:
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(Self.idleText(lastSync: app.lastSyncDate, now: context.date, detailsPause: app.detailsPause))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("sync.status")
            }
        }
    }

    static func idleText(lastSync: Date?, now: Date, detailsPause: DetailsPauseReason? = nil) -> String {
        guard let lastSync else { return "Not synced yet" }
        let updated = now.timeIntervalSince(lastSync) < 60
            ? "Updated just now"
            : "Updated \(lastSync.formatted(.relative(presentation: .named, unitsStyle: .wide)))"
        // Only the pauses the user chose; an interrupted pass just continues next time.
        guard detailsPause == .lowPowerMode || detailsPause == .lowDataMode, let note = SyncStatusText.pauseNote(detailsPause) else {
            return updated
        }
        return "\(updated). \(note)."
    }
}
