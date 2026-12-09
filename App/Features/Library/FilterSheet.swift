import LibraryStore
import SwiftUI

/// Read state, archived state and the value facets. Edits apply live to the collection behind.
struct FilterSheet: View {
    @Binding var filters: FilterSelection
    let store: LibraryStore
    let resultSummary: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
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
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: FilterFacet.self) { facet in
                FacetPickerView(facet: facet, store: store, filters: $filters)
            }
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
