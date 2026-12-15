import LibraryStore
import SwiftUI

/// The idle Search tab (before typing): recent searches, popular tags, series, and authors so
/// the tab is immediately useful without popping the keyboard up.
struct SearchBrowseView: View {
    let overview: SearchBrowseOverview
    let recentSearches: [String]
    let onPickQuery: (String) -> Void
    let onRemoveRecent: (String) -> Void
    let onClearRecents: () -> Void
    let onPickPreset: (CollectionPreset) -> Void
    var headerHidden: Binding<Bool>?
    var hidesHeaderOnScroll = false
    var headerPinnedVisible = false

    var body: some View {
        if overview.totalBooks == 0 {
            ContentUnavailableView("Search Your Library", systemImage: "magnifyingglass",
                                   description: Text("Find books by title, author, series or tag."))
                .accessibilityIdentifier("search.prompt")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !recentSearches.isEmpty {
                        recentSection
                    }
                    if !overview.popularTags.isEmpty {
                        tagsSection
                    }
                    if !overview.topSeries.isEmpty {
                        facetListSection(
                            title: "Series",
                            icon: "books.vertical",
                            values: overview.topSeries,
                            facet: .series,
                            rowIdentifier: "search.browse.series"
                        )
                    }
                    if !overview.topAuthors.isEmpty {
                        facetListSection(
                            title: "Authors",
                            icon: "person",
                            values: overview.topAuthors,
                            facet: .author,
                            rowIdentifier: "search.browse.author"
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .trackRootTabHeaderScroll(
                isHidden: headerHidden ?? .constant(false),
                enabled: hidesHeaderOnScroll && headerHidden != nil,
                isPinnedVisible: headerPinnedVisible,
                hasSearchBar: true
            )
            .background(Color(.systemGroupedBackground))
            .accessibilityIdentifier("search.prompt")
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent Searches")
                    .font(.headline)
                Spacer()
                Button("Clear", action: onClearRecents)
                    .font(.subheadline)
                    .accessibilityIdentifier("search.recent.clear")
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(recentSearches.enumerated()), id: \.element) { index, query in
                    HStack(spacing: 12) {
                        Button {
                            onPickQuery(query)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20)
                                Text(query)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("search.recent.row")

                        Button {
                            onRemoveRecent(query)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(query)")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    if index < recentSearches.count - 1 {
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
        }
    }

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tags")
                .font(.headline)
                .padding(.horizontal, 4)

            FlowLayout(spacing: 8) {
                ForEach(overview.popularTags) { tag in
                    if let id = tag.valueID {
                        Button {
                            onPickPreset(.value(.tag, NamedValue(id: id, name: tag.name)))
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "tag.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.tint)
                                Text(tag.name)
                                    .lineLimit(1)
                                Text(tag.bookCount.formatted())
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color(.secondarySystemGroupedBackground), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(tag.name), \(tag.bookCount) \(tag.bookCount == 1 ? "book" : "books")")
                        .accessibilityIdentifier("search.browse.tag")
                    }
                }
            }
        }
    }

    private func facetListSection(
        title: String,
        icon: String,
        values: [FacetValue],
        facet: FilterFacet,
        rowIdentifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(values.enumerated()), id: \.element.id) { index, value in
                    if let id = value.valueID {
                        Button {
                            onPickPreset(.value(facet, NamedValue(id: id, name: value.name)))
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: icon)
                                    .font(.subheadline)
                                    .foregroundStyle(.tint)
                                    .frame(width: 20)
                                Text(value.name)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(value.bookCount.formatted())
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(value.name), \(value.bookCount) \(value.bookCount == 1 ? "book" : "books")")
                        .accessibilityIdentifier(rowIdentifier)

                        if index < values.count - 1 {
                            Divider().padding(.leading, 44)
                        }
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
        }
    }
}

/// Compact auto-suggest chips for matching authors, series, and tags shown above live book results
/// as the user types in Search. Uses plain buttons (not `NavigationLink`) so it works cleanly
/// inside both Grid `ScrollView` and List rows.
struct SearchSuggestionsStrip: View {
    let suggestions: SearchSuggestions
    let onPickPreset: (CollectionPreset) -> Void

    var body: some View {
        if !suggestions.isEmpty {
            FlowLayout(spacing: 8) {
                ForEach(suggestions.authors) { author in
                    if let id = author.valueID {
                        chip(
                            icon: "person.fill",
                            name: author.name,
                            count: author.bookCount,
                            kindLabel: "Author",
                            identifier: "search.suggestion.author"
                        ) {
                            onPickPreset(.value(.author, NamedValue(id: id, name: author.name)))
                        }
                    }
                }
                ForEach(suggestions.series) { series in
                    if let id = series.valueID {
                        chip(
                            icon: "books.vertical.fill",
                            name: series.name,
                            count: series.bookCount,
                            kindLabel: "Series",
                            identifier: "search.suggestion.series"
                        ) {
                            onPickPreset(.value(.series, NamedValue(id: id, name: series.name)))
                        }
                    }
                }
                ForEach(suggestions.tags) { tag in
                    if let id = tag.valueID {
                        chip(
                            icon: "tag.fill",
                            name: tag.name,
                            count: tag.bookCount,
                            kindLabel: "Tag",
                            identifier: "search.suggestion.tag"
                        ) {
                            onPickPreset(.value(.tag, NamedValue(id: id, name: tag.name)))
                        }
                    }
                }
            }
            .padding(.vertical, 2)
            .accessibilityIdentifier("search.suggestions")
        }
    }

    private func chip(
        icon: String,
        name: String,
        count: Int,
        kindLabel: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption2)
                    .foregroundStyle(.tint)
                Text(name)
                    .lineLimit(1)
                Text(count.formatted())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemFill), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kindLabel): \(name), \(count) \(count == 1 ? "book" : "books")")
        .accessibilityIdentifier(identifier)
    }
}
