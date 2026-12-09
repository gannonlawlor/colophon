import LibraryStore
import SwiftUI

/// Books by date added, grouped by day, with "new since last visit" markers and per-book
/// missing-metadata indicators.
struct RecentlyAddedView: View {
    let visits: RecentlyAddedVisits
    @Environment(AppModel.self) private var app
    @State private var model: RecentlyAddedViewModel?

    /// False inside the iPad sidebar, whose detail column provides the stack.
    var embedsStack = true

    var body: some View {
        Group {
            Group {
                if let model {
                    RecentlyAddedList(model: model, visits: visits)
                } else {
                    Color.clear
                }
            }
            .serverStatusBanner()
            .navigationTitle("Recently Added")
            .browseDestinations()
            .pendingBook(.recentlyAdded)
        }
        .inNavigationStack(embedsStack)
        .onAppear {
            if model == nil { model = RecentlyAddedViewModel(store: app.store) }
        }
    }
}

private struct RecentlyAddedList: View {
    let model: RecentlyAddedViewModel
    let visits: RecentlyAddedVisits
    @Environment(AppModel.self) private var app
    @State private var selection = BookSelection()

    /// The loaded books in list order.
    private var order: [Int] { model.sections.flatMap { $0.entries.map(\.id) } }

    var body: some View {
        let highlighted = app.navigator.highlightedBook
        TimelineView(.everyMinute) { context in
            ScrollViewReader { proxy in
            List {
                Section {
                    NeedsAttentionEntry()
                    GapLegend()
                }
                ForEach(model.sections) { section in
                    Section {
                        ForEach(section.entries) { entry in
                            Group {
                                if selection.isActive {
                                    SelectableCell(id: entry.id, selection: selection, order: order) {
                                        RecentlyAddedRow(entry: entry, isNew: visits.isNew(entry.item))
                                    }
                                } else {
                                    NavigationLink(value: BrowseRoute.book(entry.id)) {
                                        RecentlyAddedRow(entry: entry, isNew: visits.isNew(entry.item),
                                                         justArrived: entry.id == highlighted)
                                    }
                                    .accessibilityIdentifier(entry.id == highlighted ? "recent.book.highlighted" : "recent.book")
                                    .bookRowActions(entry.item)
                                }
                            }
                            .id(entry.id)
                            .listRowBackground(entry.id == highlighted ? Color.accentColor.opacity(0.15) : nil)
                            .onAppear {
                                if entry.id == model.sections.last?.entries.last?.id { model.didReachEnd() }
                            }
                        }
                    } header: {
                        Text(RecentlyAddedViewModel.header(for: section.day, now: context.date, calendar: model.calendar))
                            .accessibilityIdentifier("recent.section")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.startSelection) { id in selection.begin(with: id) }
            // A book that just arrived (from a download) is scrolled to and marked.
            .onChange(of: model.sections.count + (highlighted ?? 0), initial: true) {
                guard let highlighted, order.contains(highlighted) else { return }
                withAnimation { proxy.scrollTo(highlighted, anchor: .center) }
            }
            }
        }
        .onDisappear {
            if let highlighted, order.contains(highlighted) { app.navigator.highlightedBook = nil }
        }
        .safeAreaInset(edge: .bottom) {
            if selection.isActive {
                BulkActionBar(selection: selection, order: order)
            }
        }
        .toolbar(selection.isActive ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !model.sections.isEmpty {
                    Button(selection.isActive ? "Cancel" : "Select") {
                        if selection.isActive { selection.end() } else { selection.begin() }
                    }
                    .accessibilityIdentifier("recent.select")
                }
            }
        }
        .overlay {
            if model.hasLoaded, model.sections.isEmpty {
                ContentUnavailableView("No Books Yet", systemImage: "clock",
                                       description: Text("Books added to the server show up here after a sync."))
            }
        }
        .refreshable { await app.syncNow() }
        .task(id: model.limit) { await model.run() }
        .accessibilityIdentifier("recent.list")
    }
}

private struct RecentlyAddedRow: View {
    let entry: RecentlyAddedEntry
    let isNew: Bool
    var justArrived = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let gaps = MetadataGap.gaps(for: entry.facts)
        HStack(alignment: .top, spacing: 12) {
            BookCoverView(book: entry.item, width: 40, cornerRadius: 3)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if isNew {
                        Circle().fill(.blue).frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                    }
                    Text(entry.item.title)
                        .font(.headline)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                }
                Text(entry.item.authors)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                HStack(spacing: 8) {
                    Text(entry.item.dateAdded.formatted(date: .omitted, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !gaps.isEmpty {
                        GapIcons(gaps: gaps)
                    }
                    if justArrived {
                        Text("Just arrived")
                            .font(.caption.bold())
                            .foregroundStyle(.tint)
                    }
                }
            }
            Spacer(minLength: 0)
            BookStatusIcons(isRead: entry.item.isRead, isArchived: entry.item.isArchived)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([
            isNew ? "New" : nil,
            justArrived ? "Just arrived" : nil,
            BookText.accessibilityLabel(entry.item),
            "added \(entry.item.dateAdded.formatted(date: .omitted, time: .shortened))",
            MetadataGap.accessibilityDescription(gaps),
        ].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Struck-through symbols for what a book lacks.
private struct GapIcons: View {
    let gaps: [MetadataGap]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(gaps) { gap in
                Image(systemName: gap.systemImage)
                    .symbolVariant(.slash)
                    .foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .accessibilityIdentifier("recent.gaps")
    }
}

/// The way into the needs-attention queue, with the number of books it holds.
private struct NeedsAttentionEntry: View {
    @Environment(AppModel.self) private var app
    @State private var count = LiveQuery(-1)

    var body: some View {
        let settings = app.attention
        NavigationLink(value: BrowseRoute.attention) {
            HStack(spacing: 12) {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(.orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Needs Attention").font(.headline)
                    Text(count.value < 0 ? " " : count.value == 0 ? "Nothing to fix" : count.value == 1 ? "1 book to look at" : "\(count.value.formatted()) books to look at")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("recent.attentionCount")
                }
            }
        }
        .accessibilityIdentifier("recent.needsAttention")
        .task(id: EntryKey(rules: settings.enabledRules, archived: settings.archivedFilter)) {
            await count.follow(app.store.observeAttentionBookCount(settings.enabledRules, archived: settings.archivedFilter))
        }
    }

    private struct EntryKey: Equatable {
        var rules: [AttentionRule]
        var archived: ArchivedFilter
    }
}

/// Explains the icons once, at the top; each one opens its needs-attention rule.
private struct GapLegend: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Orange icons mark missing metadata. Tap one to fix those books:")
                .font(.footnote)
                .foregroundStyle(.secondary)
            FlowLayout(spacing: 8) {
                ForEach(MetadataGap.allCases) { gap in
                    NavigationLink(value: BrowseRoute.attentionRule(gap.rule)) {
                        Label(gap.title, systemImage: gap.systemImage)
                            .symbolVariant(.slash)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.orange.opacity(0.1), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Books missing \(gap.title)")
                    .accessibilityIdentifier("recent.gap.\(gap.rawValue)")
                }
            }
        }
    }
}
