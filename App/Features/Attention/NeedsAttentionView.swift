import LibraryStore
import SwiftUI

/// The needs-attention rules with live counts. Each rule opens its books; rules can be switched
/// off (per device) and archived books are left out unless asked for.
struct NeedsAttentionView: View {
    @Environment(AppModel.self) private var app
    @State private var counts = LiveQuery<[AttentionRule: AttentionCount]>([:])
    @State private var batchAutoTag: BatchAutoTagModel?

    var body: some View {
        let settings = app.attention
        let untaggedCount = counts.value[.noTags]?.matching ?? 0
        List {
            Section {
                ForEach(settings.enabledRules) { rule in
                    let count = counts.value[rule]
                    NavigationLink(value: BrowseRoute.attentionRule(rule)) {
                        RuleRow(rule: rule, count: count)
                    }
                    .accessibilityIdentifier("attention.rule.\(rule.rawValue)")
                }
                if settings.enabledRules.isEmpty {
                    Text("Every rule is switched off. Switch some on below.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text(settings.includesArchived ? "Archived books are included." : "Archived books are not included.")
            }

            if app.unavailableReason(.edit) != nil {
                Section {
                    FeatureUnavailableNote(features: [.edit], identifier: "attention.editUnavailable")
                } footer: {
                    Text("You can still see which books need attention; fixing them needs editing.")
                }
            }

            if app.mayEditBooks, let autoTag = app.autoTag, untaggedCount > 0 {
                Section {
                    Button {
                        batchAutoTag = BatchAutoTagModel(store: app.store, service: autoTag, archived: settings.archivedFilter)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(.tint)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Auto-Tag Untagged Books")
                                    .foregroundStyle(.primary)
                                Text(untaggedCount == 1 ? "1 untagged book" : "\(untaggedCount.formatted()) untagged books")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("attention.autoTagAll")
                } footer: {
                    Text("Uses on-device Apple Intelligence to suggest tags for untagged books so you can review and save them together.")
                }
            }

            Section {
                NavigationLink {
                    AttentionRulesSettings()
                } label: {
                    Label("Choose Rules", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("attention.chooseRules")
            } footer: {
                Text("Rules use what this device knows about the library, so counts work offline. Dismissing a book hides it from one rule on this device.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Needs Attention")
        .task(id: TaskKey(rules: AttentionRule.allCases, archived: settings.archivedFilter)) {
            await counts.follow(app.store.observeAttentionCounts(AttentionRule.allCases, archived: settings.archivedFilter))
        }
        .sheet(item: $batchAutoTag) { model in
            BatchAutoTagSheet(model: model)
                .presentationSizing(.page)
        }
        .accessibilityIdentifier("attention.list")
    }

    private struct TaskKey: Equatable {
        var rules: [AttentionRule]
        var archived: ArchivedFilter
    }
}

/// Which rules count, and whether archived books are included.
struct AttentionRulesSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let settings = app.attention
        Form {
            Section {
                ForEach(AttentionRule.allCases) { rule in
                    Toggle(isOn: Binding(get: { settings.isEnabled(rule) }, set: { settings.setEnabled(rule, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(rule.title, systemImage: rule.systemImage)
                            Text(rule.explanation).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("attention.toggle.\(rule.rawValue)")
                }
            }
            Section {
                Toggle("Include Archived Books", isOn: Binding(get: { settings.includesArchived }, set: { settings.includesArchived = $0 }))
                    .accessibilityIdentifier("attention.includeArchived")
            }
        }
        .navigationTitle("Rules")
        .accessibilityIdentifier("attention.rulesList")
    }
}

private struct RuleRow: View {
    let rule: AttentionRule
    let count: AttentionCount?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: rule.systemImage)
                .symbolVariant(.slash)
                .foregroundStyle(.orange)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.title)
                if let count, count.dismissed > 0 || count.unknown > 0 {
                    Text([
                        count.dismissed > 0 ? "\(count.dismissed) dismissed" : nil,
                        count.unknown > 0 ? "\(count.unknown) not loaded yet" : nil,
                    ].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(count.map { $0.matching.formatted() } ?? "–")
                .monospacedDigit()
                .foregroundStyle(count?.matching == 0 ? .secondary : .primary)
                .accessibilityIdentifier("attention.count")
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(count.map { $0.matching == 1 ? "1 book" : "\($0.matching) books" } ?? "")
    }
}

/// One rule's books in the shared list, with the fix flow and the dismissed books.
struct AttentionRuleScreen: View {
    let rule: AttentionRule
    @Environment(AppModel.self) private var app
    @State private var counts = LiveQuery<[AttentionRule: AttentionCount]>([:])
    @State private var fixing: AttentionFixModel?
    @State private var batchAutoTag: BatchAutoTagModel?
    @State private var showsDismissed = false

    var body: some View {
        let archived = app.attention.archivedFilter
        let count = counts.value[rule]
        CollectionScreen(
            title: rule.title,
            makeModel: { app in
                var base = BookFilter()
                base.attention = AttentionScope(rule: rule)
                var filters = FilterSelection()
                filters.archived = app.attention.archivedFilter
                return LibraryViewModel(store: app.store, preferences: app.preferences, base: base, filters: filters, persistsSort: false)
            },
            note: rule.explanation,
            accessory: {
                AnyView(
                    VStack(alignment: .leading, spacing: 8) {
                        if (count?.matching ?? 0) > 0 {
                            let showsBatchTag = rule == .noTags && app.mayEditBooks && app.autoTag != nil
                            if showsBatchTag, let autoTag = app.autoTag {
                                Button {
                                    batchAutoTag = BatchAutoTagModel(store: app.store, service: autoTag, archived: archived)
                                } label: {
                                    Label("Auto-Tag All Untagged", systemImage: "sparkles")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .accessibilityIdentifier("attention.rule.autoTagAll")
                            }
                            if showsBatchTag {
                                Button {
                                    fixing = AttentionFixModel(rule: rule, store: app.store, archived: archived)
                                } label: {
                                    Label("Fix One by One", systemImage: "wand.and.stars")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .accessibilityIdentifier("attention.fix")
                            } else {
                                Button {
                                    fixing = AttentionFixModel(rule: rule, store: app.store, archived: archived)
                                } label: {
                                    Label("Fix One by One", systemImage: "wand.and.stars")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .accessibilityIdentifier("attention.fix")
                            }
                        }
                        if let dismissed = count?.dismissed, dismissed > 0 {
                            // A button, not a link: several controls share this list row, and a
                            // link would make the whole row open it.
                            Button {
                                showsDismissed = true
                            } label: {
                                Label("Dismissed (\(dismissed))", systemImage: "eye.slash")
                                    .font(.footnote)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("attention.dismissed")
                        }
                    }
                )
            }
        )
        .task(id: archived) {
            await counts.follow(app.store.observeAttentionCounts([rule], archived: archived))
        }
        .navigationDestination(isPresented: $showsDismissed) {
            AttentionDismissedScreen(rule: rule)
        }
        .fullScreenCover(item: $fixing) { model in
            AttentionFixView(model: model)
        }
        .sheet(item: $batchAutoTag) { model in
            BatchAutoTagSheet(model: model)
                .presentationSizing(.page)
        }
    }
}

/// Books dismissed from a rule, each with Restore.
struct AttentionDismissedScreen: View {
    let rule: AttentionRule
    @Environment(AppModel.self) private var app
    @State private var books = LiveQuery<[BookListItem]>([])

    var body: some View {
        List {
            Section {
                ForEach(books.value) { book in
                    // No link on the row: a row-wide link would swallow the Restore tap.
                    HStack(spacing: 12) {
                        BookCoverView(book: book, width: 36, cornerRadius: 3).frame(width: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.title).font(.headline).lineLimit(2)
                            Text(book.authors).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("attention.dismissedBook")
                        Button("Restore") { restore(book) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Restore \(book.title) to the queue")
                            .accessibilityIdentifier("attention.restore")
                    }
                    .swipeActions {
                        Button("Restore") { restore(book) }.tint(.blue)
                    }
                }
            } footer: {
                Text("Dismissed books are hidden from “\(rule.title)” on this device. Restore puts a book back in the queue.")
            }
        }
        .overlay {
            if books.value.isEmpty {
                ContentUnavailableView("Nothing Dismissed", systemImage: "eye", description: Text("Books you dismiss from this rule appear here."))
            }
        }
        .navigationTitle("Dismissed")
        .accessibilityIdentifier("attention.dismissedList")
        .task(id: app.attention.archivedFilter) {
            var query = BookQuery(sort: .title, ascending: true)
            query.filter.attention = AttentionScope(rule: rule, dismissed: true)
            query.filter.archived = app.attention.archivedFilter
            await books.follow(app.store.observeBooks(matching: query, limit: 2000))
        }
    }

    private func restore(_ book: BookListItem) {
        try? app.store.restoreAttention(bookID: book.id, rule: rule)
    }
}
