import LibraryStore
import SwiftUI

/// Read state, archived state and the value facets. Edits apply live to the collection behind.
/// On the Library itself (iPhone) it starts with the places that have no tab: Recently Added
/// and Shelves, unless they are switched on as tabs in Settings.
struct FilterSheet: View {
    @Binding var filters: FilterSelection
    let store: LibraryStore
    let resultSummary: String
    var showsPlaces = false
    @Environment(\.dismiss) private var dismiss
    @State private var definitions = LiveQuery<[CustomColumnSchema]>([])

    /// Columns with a small set of repeated values; numbers, dates and notes are left out.
    static func isFilterable(_ column: CustomColumnSchema) -> Bool {
        ["enumeration", "bool", "text", "rating"].contains(column.kind)
    }

    private func columnSummary(_ column: CustomColumnSchema) -> String {
        let values = filters.columnValues(column.key)
        switch values.count {
        case 0: return "Any"
        case 1: return values[0].label
        default: return "\(values.count) chosen"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if showsPlaces {
                    LibraryPlacesSection()
                }
                Section("Read Status") {
                    Picker("Read Status", selection: $filters.read) {
                        Text("All").tag(ReadFilter?.none)
                        Text("Unread").tag(ReadFilter?.some(.unread))
                        Text("Read").tag(ReadFilter?.some(.read))
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("filter.read")
                }
                Section {
                    Picker("Archived Books", selection: $filters.archived) {
                        Text("Hide").tag(ArchivedFilter.hide)
                        Text("Include").tag(ArchivedFilter.include)
                        Text("Only Archived").tag(ArchivedFilter.only)
                    }
                    .accessibilityIdentifier("filter.archived")
                } footer: {
                    Text("Archived books are hidden unless you include them, as on the server.")
                }
                Section {
                    ForEach(FilterFacet.allCases) { facet in
                        NavigationLink(value: facet) {
                            LabeledContent {
                                Text(summary(for: facet))
                            } label: {
                                Label(facet.title, systemImage: facet.systemImage)
                            }
                        }
                        .accessibilityIdentifier("filter.facet.\(facet.rawValue)")
                    }
                } header: {
                    Text("Filter By")
                } footer: {
                    Text("Different filters combine: books must match all of them.")
                }
                let filterable = definitions.value.filter(Self.isFilterable)
                if !filterable.isEmpty {
                    Section("Custom Columns") {
                        ForEach(filterable) { column in
                            NavigationLink(value: column) {
                                LabeledContent(column.label, value: columnSummary(column))
                            }
                            .accessibilityIdentifier("filter.column.\(column.key.dropFirst("custom_column_".count))")
                        }
                    }
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: FilterFacet.self) { facet in
                FacetPickerView(facet: facet, store: store, filters: $filters)
            }
            .navigationDestination(for: CustomColumnSchema.self) { column in
                ColumnValuePickerView(column: column, store: store, filters: $filters)
            }
            .task { await definitions.follow(store.observeCustomColumnDefinitions()) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear All") { filters.clearAll() }
                        .disabled(filters.isEmpty)
                        .accessibilityIdentifier("filter.sheetClearAll")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("filter.done")
                }
                ToolbarItem(placement: .bottomBar) {
                    Text(resultSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .presentationDetents([.large])
    }

    private func summary(for facet: FilterFacet) -> String {
        let values = filters.values(for: facet)
        switch values.count {
        case 0: return "Any"
        case 1: return values[0].name
        default: return "\(values.count) chosen"
        }
    }
}

/// A searchable list of one facet's values with book counts; tap to choose or unchoose.
struct FacetPickerView: View {
    @Binding var filters: FilterSelection
    @State private var model: FacetPickerModel

    init(facet: FilterFacet, store: LibraryStore, filters: Binding<FilterSelection>) {
        _filters = filters
        _model = State(initialValue: FacetPickerModel(facet: facet, store: store))
    }

    var body: some View {
        @Bindable var model = model
        let facet = model.facet
        let shown = model.searchText.isEmpty
            ? FacetPickerModel.ordered(model.values, selected: filters.values(for: facet))
            : model.filtered
        List {
            Section {
                ForEach(shown) { value in
                    let filterValue = FilterValue(value)
                    let chosen = filters.contains(facet, filterValue)
                    Button {
                        filters.toggle(facet, filterValue)
                    } label: {
                        HStack {
                            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                            Text(value.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(value.bookCount.formatted())
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(value.name), \(value.bookCount) \(value.bookCount == 1 ? "book" : "books")")
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("facet.value")
                }
            } footer: {
                Text(facet.combinationHint)
            }
        }
        .overlay {
            if model.hasLoaded, shown.isEmpty {
                if model.searchText.isEmpty {
                    ContentUnavailableView("No \(facet.title)", systemImage: facet.systemImage,
                                           description: Text("No book in the library has one yet."))
                } else {
                    ContentUnavailableView.search(text: model.searchText)
                }
            } else if !model.hasLoaded {
                ProgressView()
            }
        }
        .searchable(text: $model.searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(facet.title.lowercased())")
        .autocorrectionDisabled()
        .navigationTitle(facet.title)
        .toolbar {
            if !filters.values(for: facet).isEmpty {
                Button("Clear") { filters.clear(facet) }
            }
        }
        .task { await model.load() }
    }
}

/// The values of one custom column with book counts; tap to choose or unchoose.
struct ColumnValuePickerView: View {
    let column: CustomColumnSchema
    let store: LibraryStore
    @Binding var filters: FilterSelection
    @State private var values: [FacetValue]?
    @State private var searchText = ""

    var body: some View {
        let all = values ?? []
        let shown = searchText.isEmpty ? all : FacetPickerModel.filter(all, by: searchText)
        List {
            Section {
                ForEach(shown) { value in
                    let label = CustomColumnDisplay.valueLabel(value.name, schema: column)
                    let chosen = filters.containsColumn(column.key, value.name)
                    Button {
                        filters.toggleColumn(column.key, FilterSelection.ColumnChoice(value: value.name, label: "\(column.label): \(label)"))
                    } label: {
                        HStack {
                            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                            Text(label).foregroundStyle(.primary)
                            Spacer()
                            Text(value.bookCount.formatted()).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(label), \(value.bookCount) \(value.bookCount == 1 ? "book" : "books")")
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("column.value")
                }
            } footer: {
                Text(column.isMultiple ? "Books with any chosen value are shown." : "Books matching any chosen value are shown.")
            }
        }
        .overlay {
            if values == nil {
                ProgressView()
            } else if shown.isEmpty {
                if searchText.isEmpty {
                    ContentUnavailableView("No Values", systemImage: "tablecells", description: Text("No book has a \(column.label) value yet."))
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(column.label.lowercased())")
        .navigationTitle(column.label)
        .toolbar {
            if !filters.columnValues(column.key).isEmpty {
                Button("Clear") { filters.clearColumn(column.key) }
            }
        }
        .task {
            let store = self.store, column = self.column
            values = await Task.detached(priority: .userInitiated) {
                (try? store.customColumnValues(key: column.key, multiple: column.isMultiple)) ?? []
            }.value
        }
    }
}

/// Recently Added (with the count of books added since the last visit) and Shelves, each only
/// while it has no tab (Settings → Tab Bar). Choosing one closes the sheet and opens it on the
/// Library tab.
struct LibraryPlacesSection: View {
    @Environment(AppModel.self) private var app
    @Environment(RecentlyAddedVisits.self) private var visits: RecentlyAddedVisits?
    @Environment(\.dismiss) private var dismiss
    @State private var newBooks = LiveQuery(0)

    var body: some View {
        Section {
            if !app.navigator.showsRecentlyAddedTab {
                place("Recently Added", "clock", .recentlyAdded, id: "filter.place.recentlyAdded", count: newBooks.value)
            }
            if !app.navigator.showsShelvesTab {
                place("Shelves", "square.stack", .shelves, id: "filter.place.shelves")
            }
        } header: {
            Text("Browse")
        }
        // The badge counts books added since the last visit; restarts when a visit begins.
        .task(id: visits?.lastVisit) {
            guard let since = visits?.lastVisit else { return }
            await newBooks.follow(app.store.observeBookCount(addedAfter: since))
        }
    }

    private func place(_ title: String, _ image: String, _ destination: AppNavigator.Destination, id: String, count: Int = 0) -> some View {
        Button {
            dismiss()
            app.navigator.open(destination)
        } label: {
            HStack {
                Label {
                    Text(title).foregroundStyle(Color.primary)
                } icon: {
                    Image(systemName: image)
                }
                Spacer()
                if count > 0 {
                    Text(count.formatted())
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.red, in: .capsule)
                        .accessibilityIdentifier("\(id).badge")
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
            }
            .contentShape(.rect)
        }
        .accessibilityLabel(count > 0 ? "\(title), \(count) new" : title)
        .accessibilityIdentifier(id)
    }
}
