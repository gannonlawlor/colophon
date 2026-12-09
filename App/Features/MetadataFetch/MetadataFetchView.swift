import CWAClient
import LibrarySync
import SwiftUI

/// Where a metadata fetch was started, which decides what "Apply" does.
enum MetadataFetchContext {
    /// From the metadata editor: the choices go into the editor's draft, and with `save` the
    /// editor saves them (its usual per-field progress).
    case editor(onApply: @MainActor (ReviewedProposal, _ save: Bool) -> Void)
    /// From book detail: "Apply and Review" opens the editor with the choices; "Apply and Save"
    /// saves from the comparison screen.
    case detail(onReview: @MainActor (ReviewedProposal) -> Void)
}

/// Search providers for a book and pick a result to compare.
struct MetadataFetchView: View {
    @State var model: MetadataSearchModel
    let context: MetadataFetchContext
    let service: MetadataFetchService
    let vocabulary: LibraryVocabulary
    let canEdit: Bool
    @Environment(\.dismiss) private var dismiss
    @FocusState private var queryFocused: Bool
    @State private var showsDetails = false
    @State private var editingProviders = false

    var body: some View {
        NavigationStack {
            List {
                querySection
                if !model.providers.isEmpty {
                    providerSection
                }
                resultsSection
                if model.lastQuery != nil, !model.providers.isEmpty {
                    detailsSection
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Fetch Metadata")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        model.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("fetch.close")
                }
            }
            .navigationDestination(isPresented: $editingProviders) {
                MetadataProvidersScreen(providers: model.knownProviders, initial: model.choice, onDone: { model.setChoice($0) })
            }
            .navigationDestination(for: MetadataProposal.self) { proposal in
                ProposalComparisonView(
                    model: ProposalComparisonModel(subject: model.subject, proposal: proposal, service: service,
                                                   vocabulary: vocabulary, canEdit: canEdit),
                    context: context,
                    onFinished: { dismiss() }
                )
            }
        }
        .task {
            if model.lastQuery == nil { model.search() }
        }
    }

    private var querySection: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Title, author or ISBN", text: $model.query)
                    .submitLabel(.search)
                    .focused($queryFocused)
                    .autocorrectionDisabled()
                    .onSubmit { model.search() }
                    .accessibilityIdentifier("fetch.query")
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                        queryFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.queryOptions) { option in
                        Button(option.label) { model.search(option) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(option.query == model.lastQuery ? .accentColor : .secondary)
                            .accessibilityIdentifier("fetch.option")
                    }
                    Button {
                        queryFocused = false
                        model.search()
                    } label: {
                        Label("Search", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(model.query.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("fetch.search")
                }
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
        } footer: {
            if !model.statusText.isEmpty {
                Text(model.statusText).accessibilityIdentifier("fetch.status")
            }
        }
    }

    private var providerSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.searchable) { provider in
                        ProviderChip(provider: provider, state: model.states[provider.id], count: model.count(for: provider.id),
                                     isSelected: model.providerFilter.contains(provider.id)) {
                            model.toggleFilter(provider.id)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
        } header: {
            HStack(spacing: 16) {
                Text("Providers")
                Spacer()
                if !model.providerFilter.isEmpty {
                    Button("Show All") { model.providerFilter = [] }
                        .font(.footnote)
                        .textCase(nil)
                }
                Button("Rank and Choose") { editingProviders = true }
                    .font(.footnote)
                    .textCase(nil)
                    .accessibilityIdentifier("fetch.editProviders")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !model.skipped.isEmpty {
                    Text("Not asked (switched off in Colophon): \(model.skipped.map(\.name).joined(separator: ", ")).")
                }
                if !model.switchedOff.isEmpty {
                    Text("Not searched (switched off on the server): \(model.switchedOff.map(\.name).joined(separator: ", ")).")
                }
            }
        }
    }

    /// What each provider answered and how long it took, to see why a search came back thin.
    private var detailsSection: some View {
        Section {
            DisclosureGroup("Search Details", isExpanded: $showsDetails) {
                ForEach(model.details) { detail in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(detail.name)
                        Text(detail.outcome)
                            .font(.footnote)
                            .foregroundStyle(detail.isFailure ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("fetch.detail.\(detail.id)")
                }
                ShareLink(item: model.detailsText) {
                    Label("Share Details", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("fetch.shareDetails")
            }
        } footer: {
            if showsDetails {
                Text(MetadataSearchModel.detailsNote)
            }
        }
    }

    @ViewBuilder
    private var resultsSection: some View {
        if let error = model.loadError {
            Section {
                ContentUnavailableView {
                    Label("Can’t Search", systemImage: "exclamationmark.magnifyingglass")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { model.search() }
                }
            }
        } else if model.visibleProposals.isEmpty {
            Section {
                if model.isSearching {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Asking the providers… this can take a while.").foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("fetch.searching")
                } else if model.lastQuery != nil {
                    ContentUnavailableView("No Results", systemImage: "magnifyingglass",
                                           description: Text("Try the title alone, an ISBN, or fewer words. Search Details below shows what each provider answered."))
                        .accessibilityIdentifier("fetch.noResults")
                }
            }
        } else {
            Section {
                ForEach(model.visibleProposals) { proposal in
                    NavigationLink(value: proposal) {
                        ProposalRowView(proposal: proposal)
                    }
                    .accessibilityIdentifier("fetch.result")
                }
                if model.isSearching {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("More providers are still answering…").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(model.choice.hasOrder ? "Your Provider Order, Best Match First" : "Best Matches First")
            }
        }
    }
}

/// A provider in the filter row, with its progress.
private struct ProviderChip: View {
    let provider: MetadataProvider
    let state: MetadataSearchModel.ProviderState?
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                switch state {
                case .searching, .waiting:
                    ProgressView().controlSize(.mini)
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .done, nil:
                    EmptyView()
                }
                Text(provider.name).lineLimit(1)
                if case .done = state {
                    Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .font(.footnote)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isSelected ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .capsule)
            .overlay(Capsule().strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Shows only this provider’s results")
        .accessibilityIdentifier("fetch.provider.\(provider.id)")
    }

    private var accessibilityText: String {
        switch state {
        case .searching, .waiting: "\(provider.name), searching"
        case .failed(let message): "\(provider.name), did not answer: \(message)"
        case .done: "\(provider.name), \(count) \(count == 1 ? "result" : "results")"
        case nil: provider.name
        }
    }
}

/// One result: cover, title, authors, year and publisher, provider.
struct ProposalRowView: View {
    let proposal: MetadataProposal
    @ScaledMetric(relativeTo: .body) private var thumbWidth: CGFloat = 44

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RemoteCoverThumbnail(url: proposal.coverURL, width: min(thumbWidth, 70))
            VStack(alignment: .leading, spacing: 3) {
                Text(proposal.title)
                    .font(.headline)
                    .lineLimit(3)
                if !proposal.authors.isEmpty {
                    Text(proposal.authors.joined(separator: ", "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                let facts = [proposal.year.map(String.init), proposal.publisher, proposal.series.map { s in proposal.seriesIndex.map { "\(s) #\(SeriesIndexValue.text($0))" } ?? s }]
                    .compactMap { $0 }
                if !facts.isEmpty {
                    Text(facts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(proposal.record.providerName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.12), in: .capsule)
                    .foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// A provider's cover from its public URL, or a plain placeholder.
struct RemoteCoverThumbnail: View {
    let url: String?
    let width: CGFloat

    var body: some View {
        Group {
            if let url = url.flatMap(URL.init(string:)) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 4).fill(.quaternary)
            .overlay(Image(systemName: "book.closed").foregroundStyle(.tertiary))
    }
}
