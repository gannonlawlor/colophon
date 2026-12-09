#if SHELFMARK
import Foundation
import Observation
import SwiftUI

/// Release search for one book: grouped by format, preferred formats first, filterable.
@MainActor
@Observable
final class ShelfmarkReleasesModel {
    enum Phase: Equatable {
        case searching
        case loaded
        case failed(String)
    }

    private(set) var phase: Phase = .searching
    private(set) var releases: [ShelfmarkRelease] = []
    private(set) var errors: [String] = []
    var sort: ShelfmarkReleaseArrangement.Sort = .recommended
    var filter = ShelfmarkReleaseArrangement.Filter()
    let arrangement: ShelfmarkReleaseArrangement
    private let book: ShelfmarkBook
    private let client: ShelfmarkClient

    init(book: ShelfmarkBook, client: ShelfmarkClient, arrangement: ShelfmarkReleaseArrangement) {
        self.book = book
        self.client = client
        self.arrangement = arrangement
    }

    var groups: [ShelfmarkReleaseArrangement.Group] { arrangement.groups(releases, filter: filter, sort: sort) }
    var facets: (formats: [String], languages: [String], sources: [String]) { ShelfmarkReleaseArrangement.facets(releases) }
    var shownCount: Int { groups.reduce(0) { $0 + $1.releases.count } }

    func load() async {
        phase = .searching
        do {
            let result = try await client.releases(ShelfmarkReleaseQuery(book: book))
            releases = result.releases
            errors = result.errors
            phase = .loaded
        } catch {
            phase = .failed(ShelfmarkCenter.message(for: error))
        }
    }

    func toggle(_ value: String, in keyPath: WritableKeyPath<ShelfmarkReleaseArrangement.Filter, Set<String>>) {
        if filter[keyPath: keyPath].contains(value) { filter[keyPath: keyPath].remove(value) } else { filter[keyPath: keyPath].insert(value) }
    }
}

struct ShelfmarkReleasesScreen: View {
    enum Purpose: Equatable {
        /// Download or request for this user.
        case acquire
        /// An admin picking the release for a book-level request.
        case fulfil(requestID: Int)
    }

    let book: ShelfmarkBook
    let purpose: Purpose
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: ShelfmarkReleasesModel?
    @State private var chosen: ShelfmarkRelease?
    @State private var outcome: String?

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Releases")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard model == nil, let client = app.shelfmark.client else { return }
            let model = ShelfmarkReleasesModel(book: book, client: client, arrangement: app.shelfmark.arrangement)
            self.model = model
            await model.load()
        }
        .sheet(item: $chosen) { release in
            ShelfmarkConfirmSheet(book: book, release: release, action: action(for: release), fulfilRequestID: requestID) { result in
                outcome = result.message
                if requestID != nil { dismiss() }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var requestID: Int? {
        if case .fulfil(let id) = purpose { return id }
        return nil
    }

    private func action(for release: ShelfmarkRelease) -> ShelfmarkCapabilities.Action {
        requestID != nil ? .download : (app.shelfmark.capabilities?.action(for: release) ?? .download)
    }

    @ViewBuilder private func content(_ model: ShelfmarkReleasesModel) -> some View {
        @Bindable var model = model
        List {
            if let outcome {
                Section {
                    Label(outcome, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("shelfmark.releases.outcome")
                    NavigationLink("Show Downloads") { ShelfmarkDownloadsView() }
                }
            }
            switch model.phase {
            case .searching:
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Searching every source. This can take a few minutes.")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("shelfmark.releases.searching")
                }
            case .failed(let message):
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .accessibilityIdentifier("shelfmark.releases.error")
                    Button("Try Again") { Task { await model.load() } }
                }
            case .loaded:
                if !model.errors.isEmpty {
                    Section {
                        ForEach(model.errors, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
                    } footer: {
                        Text("Results from the other sources are below.")
                    }
                }
                if model.releases.isEmpty {
                    ContentUnavailableView("No Releases", systemImage: "tray",
                                           description: Text("None of the server's sources has this book."))
                        .accessibilityIdentifier("shelfmark.releases.none")
                } else if model.shownCount == 0 {
                    ContentUnavailableView("No Matches", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("No release matches the filter."))
                }
                ForEach(model.groups) { group in
                    Section {
                        ForEach(group.releases) { release in
                            Button {
                                chosen = release
                            } label: {
                                ShelfmarkReleaseRow(release: release, action: action(for: release))
                                    .contentShape(.rect)
                            }
                            // Plain, so only the action word is tinted, not the whole row.
                            .buttonStyle(.plain)
                            .disabled(action(for: release) == .unavailable)
                            .accessibilityIdentifier("shelfmark.release")
                        }
                    } header: {
                        Text("\(group.title) · \(group.releases.count)")
                            .accessibilityIdentifier("shelfmark.releases.group.\(group.format.isEmpty ? "other" : group.format)")
                    }
                }
            }
        }
        .toolbar {
            if model.phase == .loaded, !model.releases.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Sort", selection: $model.sort) {
                            ForEach(ShelfmarkReleaseArrangement.Sort.allCases) { Text($0.label).tag($0) }
                        }
                        let facets = model.facets
                        filterMenu("Format", facets.formats, \.formats, label: { $0.uppercased() }, model: model)
                        filterMenu("Language", facets.languages, \.languages, label: ShelfmarkReleaseRow.languageName, model: model)
                        filterMenu("Source", facets.sources, \.sources, label: { $0 }, model: model)
                        if model.filter.isActive {
                            Button("Clear Filters", role: .destructive) { model.filter = .init() }
                        }
                    } label: {
                        Label("Sort and Filter", systemImage: model.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityIdentifier("shelfmark.releases.filter")
                }
            }
        }
        .searchable(text: $model.filter.text, prompt: "Filter releases")
    }

    @ViewBuilder private func filterMenu(_ title: String, _ values: [String], _ keyPath: WritableKeyPath<ShelfmarkReleaseArrangement.Filter, Set<String>>,
                                         label: @escaping (String) -> String, model: ShelfmarkReleasesModel) -> some View {
        if values.count > 1 {
            Menu(title) {
                ForEach(values, id: \.self) { value in
                    Button {
                        model.toggle(value, in: keyPath)
                    } label: {
                        if model.filter[keyPath: keyPath].contains(value) {
                            Label(label(value), systemImage: "checkmark")
                        } else {
                            Text(label(value))
                        }
                    }
                }
            }
        }
    }
}

/// One release: title, source, size, language and hints, and what tapping it does.
struct ShelfmarkReleaseRow: View {
    let release: ShelfmarkRelease
    let action: ShelfmarkCapabilities.Action

    static func sourceName(_ release: ShelfmarkRelease) -> String {
        let source = release.source.replacingOccurrences(of: "_", with: " ").capitalized
        if let indexer = release.indexer, !indexer.isEmpty, indexer.caseInsensitiveCompare(source) != .orderedSame {
            return "\(indexer) (\(source))"
        }
        return source
    }

    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code.uppercased()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(release.title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                Text(Self.sourceName(release))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ShelfmarkFlow(items: hints)
            }
            Spacer(minLength: 0)
            Text(actionLabel)
                .font(.caption.bold())
                .foregroundStyle(action == .unavailable ? Color.secondary : Color.accentColor)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([release.title, Self.sourceName(release)] + hints + [actionLabel]).joined(separator: ", "))
    }

    private var actionLabel: String {
        switch action {
        case .download: "Download"
        case .requestRelease, .requestBook: "Request"
        case .unavailable: "Not allowed"
        }
    }

    private var hints: [String] {
        var hints: [String] = []
        if let format = release.format { hints.append(format.uppercased()) }
        if let size = release.size { hints.append(size) }
        if let language = release.language { hints.append(Self.languageName(language)) }
        if let proto = release.protocol { hints.append(proto.displayName) }
        if let seeders = release.seeders { hints.append("\(seeders) seeders") }
        if release.extra["freeleech"]?.bool == true { hints.append("Freeleech") }
        return hints
    }
}

/// Small capsules that wrap.
struct ShelfmarkFlow: View {
    let items: [String]

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(items, id: \.self) { item in
                Text(item)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: .capsule)
            }
        }
    }
}
#endif
