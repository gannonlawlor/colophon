import LibraryStore
import SwiftUI

/// Books by date added, grouped by day, with "new since last visit" markers and per-book
/// missing-metadata indicators. Pushed on the Library tab on iPhone, a sidebar place on iPad;
/// both provide the navigation stack and the visits (in the environment).
struct RecentlyAddedView: View {
    @Environment(AppModel.self) private var app
    @Environment(RecentlyAddedVisits.self) private var visits: RecentlyAddedVisits?
    @State private var model: RecentlyAddedViewModel?

    var body: some View {
        Group {
            if let model, let visits {
                RecentlyAddedList(model: model, visits: visits)
            } else {
                Color.clear
            }
        }
        .serverStatusBanner()
        .navigationTitle("Recently Added")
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

    /// Loads the next books when the last loaded one shows.
    private func reached(_ entry: RecentlyAddedEntry) {
        if entry.id == model.sections.last?.entries.last?.id { model.didReachEnd() }
    }

    /// The loaded books in list order.
    private var order: [Int] { model.sections.flatMap { $0.entries.map(\.id) } }

    var body: some View {
        TimelineView(.everyMinute) { context in
            List {
                NeedsAttentionSection(preferences: app.preferences)
                ForEach(model.sections) { section in
                    Section {
                        // Selecting or browsing is chosen once per section, not per row: a
                        // `List` counts rows without building them only when every element of
                        // a `ForEach` has a fixed structure (docs/PERFORMANCE.md).
                        if selection.isActive {
                            ForEach(section.entries) { entry in
                                SelectableCell(id: entry.id, selection: selection, order: order) {
                                    RecentlyAddedRow(entry: entry, isNew: visits.isNew(entry.item))
                                }
                                .onAppear { reached(entry) }
                            }
                        } else {
                            ForEach(section.entries) { entry in
                                NavigationLink(value: BrowseRoute.book(entry.id)) {
                                    RecentlyAddedRow(entry: entry, isNew: visits.isNew(entry.item))
                                }
                                .accessibilityIdentifier("recent.book")
                                .bookRowActions(entry.item)
                                .onAppear { reached(entry) }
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
                }
            }
            Spacer(minLength: 0)
            BookStatusIcons(isRead: entry.item.isRead, isArchived: entry.item.isArchived)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([
            isNew ? "New" : nil,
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

/// Collapsible Needs Attention summary at the top of Recently Added. Collapsed by default
/// to a single compact row; expands to open the queue and jump to individual missing-metadata rules.
private struct NeedsAttentionSection: View {
    let preferences: BrowsingPreferences
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var count = LiveQuery(-1)
    @State private var isExpanded: Bool

    init(preferences: BrowsingPreferences) {
        self.preferences = preferences
        _isExpanded = State(initialValue: preferences.isRecentlyAddedAttentionExpanded)
    }

    private var countSummary: String {
        if count.value < 0 { return "" }
        if count.value == 0 { return "Nothing to fix" }
        return count.value == 1 ? "1 book" : "\(count.value.formatted()) books"
    }

    var body: some View {
        let settings = app.attention
        Section {
            Button {
                let next = !isExpanded
                preferences.isRecentlyAddedAttentionExpanded = next
                withAnimation(.snappy) { isExpanded = next }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(.orange)
                        .font(.body)
                        .accessibilityHidden(true)
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Needs Attention")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            if !countSummary.isEmpty {
                                Text(countSummary)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        Spacer(minLength: 8)
                    } else {
                        Text("Needs Attention")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if !countSummary.isEmpty {
                            Text(countSummary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("recent.attentionToggle")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(isExpanded ? "Collapses the Needs Attention card" : "Expands the Needs Attention card")

            if isExpanded {
                NavigationLink(value: BrowseRoute.attention) {
                    Text("Open Needs Attention")
                }
                .accessibilityIdentifier("recent.needsAttention")
                GapLegend()
            }
        }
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
