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
            role: .library,
            showsSyncStatus: true
        )
    }
}

/// The Search tab: the library's search on a screen of its own. Nothing is listed until there
/// is something to look for (text, or a filter); results take the same layout, sort, filters
/// and selection as every other collection.
struct SearchView: View {
    /// False inside the iPad sidebar, whose detail column provides the stack.
    var embedsStack = true

    var body: some View {
        if embedsStack {
            TabStack(tab: .search) { screen }
        } else {
            screen
                .browseDestinations()
                .pendingBook()
        }
    }

    private var screen: some View {
        CollectionScreen(
            title: "Search",
            makeModel: { app in
                LibraryViewModel(store: app.store, preferences: app.preferences, persistsSort: false)
            },
            role: .search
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
            }
        )
    }
}

/// What a collection screen is, which decides where its search lives and what its menu offers.
enum CollectionRole {
    /// The Library itself. With tabs its search is the Search tab; Add Books is in its menu.
    case library
    /// The Search tab: nothing is listed before a search, and choosing the tab starts one.
    case search
    /// A collection pushed from somewhere (a shelf, an author, a series, a tag): it keeps a
    /// search field of its own, for searching within it.
    case collection
}

/// A sortable, filterable collection: the Library tab, the Search tab and every collection
/// opened from them share this screen. Its controls are in one menu in the navigation bar.
struct CollectionScreen: View {
    let title: String
    let makeModel: @MainActor (AppModel) -> LibraryViewModel
    var role = CollectionRole.collection
    var showsSyncStatus = false
    /// Shown above the results (e.g. a magic shelf's note).
    var note: String?
    /// Extra controls above the results (e.g. the needs-attention fix button).
    var accessory: (() -> AnyView)?

    @Environment(AppModel.self) private var app

    var body: some View {
        CollectionHost(
            app: app,
            title: title,
            makeModel: makeModel,
            role: role,
            showsSyncStatus: showsSyncStatus,
            note: note,
            accessory: accessory
        )
    }
}

/// Holds the `LibraryViewModel` eagerly from frame 1 so `.searchable`, `.toolbar`, and the initial
/// content mount together on first presentation instead of popping in after `.onAppear`.
private struct CollectionHost: View {
    @State private var model: LibraryViewModel
    let title: String
    let role: CollectionRole
    let showsSyncStatus: Bool
    let note: String?
    let accessory: (() -> AnyView)?

    @Environment(AppModel.self) private var app

    init(
        app: AppModel,
        title: String,
        makeModel: @MainActor (AppModel) -> LibraryViewModel,
        role: CollectionRole,
        showsSyncStatus: Bool,
        note: String?,
        accessory: (() -> AnyView)?
    ) {
        _model = State(initialValue: makeModel(app))
        self.title = title
        self.role = role
        self.showsSyncStatus = showsSyncStatus
        self.note = note
        self.accessory = accessory
    }

    var body: some View {
        CollectionContent(model: model, title: title, role: role, showsSyncStatus: showsSyncStatus,
                          note: note, accessory: accessory)
    }
}

private struct CollectionContent: View {
    @Bindable var model: LibraryViewModel
    let title: String
    let role: CollectionRole
    let showsSyncStatus: Bool
    let note: String?
    let accessory: (() -> AnyView)?

    @Environment(AppModel.self) private var app
    @State private var showsFilters = false
    @State private var showsAddBooks = false
    /// Why Add Books cannot upload for this account (shown instead of the sheet).
    @State private var uploadUnavailable: String?
    @State private var searchPresented = false
    @State private var totalBooks = LiveQuery(-1)
    @State private var searchBrowse = LiveQuery(SearchBrowseOverview.empty)
    @State private var suggestions = SearchSuggestions.empty
    @State private var recentSearches: [String] = []
    @State private var selectedPreset: CollectionPreset?
    @State private var headerHidden = false

    /// Root tabs on iPhone hide their header once scrolled down.
    private var hidesHeaderOnScroll: Bool {
        app.navigator.usesTabs && (role == .library || role == .search)
    }

    private var headerPinnedVisible: Bool {
        model.selection.isActive || searchPresented
    }

    /// With tabs the Library's search is the Search tab. The sidebar layout has none: there
    /// the Library keeps its field.
    private var showsSearchField: Bool {
        role != .library || !app.navigator.usesTabs
    }

    /// The Search tab before a search: nothing to list yet.
    private var awaitsSearch: Bool {
        role == .search && model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.isSearching && model.filters.isEmpty
    }

    var body: some View {
        Group {
            if awaitsSearch {
                SearchBrowseView(
                    overview: searchBrowse.value,
                    recentSearches: recentSearches,
                    onPickQuery: { query in
                        model.searchText = query
                        app.preferences.recordSearch(query)
                        recentSearches = app.preferences.recentSearches
                    },
                    onRemoveRecent: { query in
                        app.preferences.removeRecentSearch(query)
                        recentSearches = app.preferences.recentSearches
                    },
                    onClearRecents: {
                        app.preferences.clearRecentSearches()
                        recentSearches = []
                    },
                    onPickPreset: { preset in
                        selectedPreset = preset
                    },
                    headerHidden: $headerHidden,
                    hidesHeaderOnScroll: hidesHeaderOnScroll,
                    headerPinnedVisible: headerPinnedVisible
                )
            } else {
                BookCollectionView(
                    collection: model.collection,
                    layout: model.layout,
                    scrollResetKey: model.collection.generation,
                    selection: model.selection,
                    headerHidden: $headerHidden,
                    hidesHeaderOnScroll: hidesHeaderOnScroll,
                    headerPinnedVisible: headerPinnedVisible,
                    hasSearchBar: showsSearchField
                ) {
                    header
                }
                .overlay { emptyState }
                .refreshable { await app.syncNow() }
            }
        }
        .serverStatusBanner()
        .safeAreaInset(edge: .bottom) {
            if model.selection.isActive {
                BulkActionBar(selection: model.selection, order: model.collection.ids)
            }
        }
        .toolbar(model.selection.isActive ? .hidden : .automatic, for: .tabBar)
        .onChange(of: model.collection.ids) { _, ids in model.selection.retain(only: ids) }
        .onChange(of: awaitsSearch) { _, idle in
            if idle { model.selection.end() }
            if headerHidden { headerHidden = false }
        }
        .onChange(of: model.collection.generation) {
            if headerHidden { headerHidden = false }
        }
        .rootTabHeaderStyle(title: title, isHidden: headerHidden, enabled: hidesHeaderOnScroll)
        .modifier(CollectionSearch(
            isShown: showsSearchField,
            collapsesOnScroll: hidesHeaderOnScroll && role == .search,
            text: $model.searchText,
            isPresented: $searchPresented
        ))
        // Explicit deep-link/shortcut navigation to Search focuses the field; tab switches do not.
        .onChange(of: app.navigator.searchActivations, initial: true) { _, count in
            if role == .search, count > 0, model.searchText.isEmpty { searchPresented = true }
        }
        .toolbar { toolbar }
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
            FilterSheet(filters: $model.filters, store: app.store, resultSummary: model.resultSummary)
                .presentationSizing(.form)
        }
        // The layout is one preference for every collection: pick up a change made elsewhere.
        .onAppear {
            model.adoptSavedLayout()
            if role == .search { recentSearches = app.preferences.recentSearches }
        }
        .onSubmit(of: .search) {
            if role == .search { recordCurrentSearch() }
        }
        .navigationDestination(item: $selectedPreset) { preset in
            PresetCollectionScreen(preset: preset)
        }
        .task(id: model.collection.generation) { await model.collection.run() }
        .task { await totalBooks.follow(app.store.observeTotalBookCount()) }
        .task {
            guard role == .search else { return }
            await searchBrowse.follow(app.store.observeSearchBrowseOverview())
        }
        .task(id: model.searchText) {
            guard role == .search else { return }
            let query = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                suggestions = .empty
                return
            }
            let store = app.store
            let found = await Task.detached(priority: .userInitiated) {
                (try? store.searchSuggestions(matching: query)) ?? .empty
            }.value
            guard !Task.isCancelled else { return }
            suggestions = found
        }
    }

    private func recordCurrentSearch() {
        app.preferences.recordSearch(model.searchText)
        recentSearches = app.preferences.recentSearches
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsSyncStatus, case .failed = app.syncActivity, app.reachability.availability == .available {
                SyncFailureLine()
            }
            if searchPresented {
                // The navigation bar hides its buttons while the search field is active; keep
                // sort and filters reachable so they compose with the search.
                HStack(spacing: 12) {
                    Menu {
                        sortPickers(compact: false)
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                    .accessibilityIdentifier("library.sortMenu")
                    filterButton
                    if !awaitsSearch, model.collection.count > 0, !model.selection.isActive {
                        Button {
                            model.selection.begin()
                        } label: {
                            Label("Select", systemImage: "checkmark.circle")
                        }
                        .accessibilityIdentifier("library.select")
                    }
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
            if role == .search, !suggestions.isEmpty {
                SearchSuggestionsStrip(suggestions: suggestions) { preset in
                    recordCurrentSearch()
                    selectedPreset = preset
                }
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

    /// One button: selecting shows Done; otherwise the menu with everything else.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.selection.isActive || !(hidesHeaderOnScroll && headerHidden) {
            ToolbarItem(placement: .topBarTrailing) {
                if model.selection.isActive {
                    Button("Cancel") { model.selection.end() }
                        .accessibilityIdentifier("library.selectCancel")
                } else {
                    moreMenu
                }
            }
        }
    }

    /// Select and Add Books, the layout, the sort and the filters, as in Apple Books.
    private var moreMenu: some View {
        Menu {
            Section {
                if !awaitsSearch, model.collection.count > 0 {
                    Button {
                        model.selection.begin()
                    } label: {
                        Label("Select", systemImage: "checkmark.circle")
                    }
                    .accessibilityIdentifier("library.select")
                }
                if role == .library {
                    // Kept without the upload permission, so the reason can be found: it says why.
                    let unavailable = app.unavailableReason(.upload)
                    Button {
                        if let unavailable { uploadUnavailable = unavailable } else { showsAddBooks = true }
                    } label: {
                        Label("Add Books…", systemImage: "plus")
                    }
                    .disabled(unavailable == nil && app.writeBlockReason != nil)
                    .accessibilityHint(unavailable == nil ? "" : "Uploading isn’t available to this account. Double-tap to hear why.")
                    .accessibilityIdentifier("library.addBooks")
                    .keyboardShortcut("o")
                }
                filterButton
            }
            Picker("Layout", selection: $model.layout) {
                Label("Grid", systemImage: "square.grid.2x2").tag(BookLayout.grid)
                    .accessibilityIdentifier("library.layout.grid")
                Label("List", systemImage: "list.bullet").tag(BookLayout.list)
                    .accessibilityIdentifier("library.layout.list")
            }
            .pickerStyle(.inline)
            .labelsHidden()
            sortPickers(compact: true)
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("library.more")
        .accessibilityValue(model.filters.isEmpty ? "" : "\(model.filters.activeCount) filters active")
    }

    /// The sort and its direction. In the overflow menu the direction is one row that opens the
    /// two choices, so the whole menu fits a phone without scrolling.
    @ViewBuilder
    private func sortPickers(compact: Bool) -> some View {
        let order = Picker(selection: $model.ascending) {
            Text(model.sort.directionTitle(ascending: model.sort.defaultAscending)).tag(model.sort.defaultAscending)
            Text(model.sort.directionTitle(ascending: !model.sort.defaultAscending)).tag(!model.sort.defaultAscending)
        } label: {
            Text(compact ? model.sort.directionTitle(ascending: model.ascending) : "Order")
        }
        if compact {
            // Toggles, not a picker: a picker's section loses the "Sort By" heading in a menu.
            Section("Sort By") {
                ForEach(BookSort.allCases, id: \.self) { sort in
                    Toggle(sort.title, isOn: Binding(get: { model.sort == sort },
                                                     set: { if $0 { model.sort = sort } }))
                }
                order.pickerStyle(.menu).accessibilityIdentifier("library.sortOrder")
            }
        } else {
            Picker("Sort By", selection: $model.sort) {
                ForEach(BookSort.allCases, id: \.self) { sort in
                    Text(sort.title).tag(sort)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            order.pickerStyle(.inline).labelsHidden()
        }
    }

    private var filterButton: some View {
        Button {
            showsFilters = true
        } label: {
            Label("Filters…", systemImage: model.filters.isEmpty
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            if !model.filters.isEmpty {
                Text("\(model.filters.activeCount) active")
            }
        }
        .accessibilityIdentifier("library.filters")
        .accessibilityValue(model.filters.isEmpty ? "None" : "\(model.filters.activeCount) active")
    }
}

/// A collection's search field, under the navigation bar. On the Search root tab it collapses
/// automatically when scrolling down so the header disappears without hiding the navigation bar.
private struct CollectionSearch: ViewModifier {
    let isShown: Bool
    var collapsesOnScroll = false
    @Binding var text: String
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        if isShown {
            content
                .searchable(text: $text, isPresented: $isPresented,
                            placement: .navigationBarDrawer(displayMode: collapsesOnScroll ? .automatic : .always),
                            prompt: "Title, author, series, tag")
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        } else {
            content
        }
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

/// Shown on Home and Library only when a sync fails while the server is reachable, so idle and
/// background sync updates never pop in or shift the layout when switching tabs.
struct SyncFailureLine: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if case .failed(let message) = app.syncActivity, app.reachability.availability == .available {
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
            .accessibilityIdentifier("sync.error")
        }
    }
}

/// "Updated 5 minutes ago" / "Syncing…" / a failure with its reason and Retry (shown in Settings → Sync).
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
