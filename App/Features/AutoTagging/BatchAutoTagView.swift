import LibraryStore
import LibrarySync
import Observation
import SwiftUI

/// Generates on-device tag suggestions across all untagged books, lets the user review/adjust
/// them, and saves the chosen tags sequentially through `BookEditor`.
@MainActor
@Observable
final class BatchAutoTagModel: Identifiable {
    enum Stage: Equatable {
        case unavailable(String)
        case loading
        case empty
        case generating
        case reviewing
        case saving
        case finished
    }

    struct BookEntry: Identifiable, Equatable {
        enum Phase: Equatable {
            case pending
            case generating
            case ready
            case generationFailed(String)
            case saving
            case saved
            case unchanged
            case saveFailed(String)
        }

        let id: Int
        let input: AutoTagBookInput
        let authorsText: String
        var suggested: [SuggestedTag] = []
        var selected: Set<String> = []
        var phase: Phase = .pending

        var title: String { input.title }
        var hasDescription: Bool { input.hasDescription }

        var selectedTags: [String] {
            suggested.map(\.name).filter { selected.contains($0) }
        }

        var isReadyToSave: Bool {
            phase == .ready && !selectedTags.isEmpty
        }

        var canRetrySave: Bool {
            if case .saveFailed = phase { return !selectedTags.isEmpty }
            return false
        }
    }

    nonisolated let id = UUID()
    private(set) var stage: Stage = .loading
    private(set) var entries: [BookEntry] = []
    private(set) var savingTotal = 0
    private(set) var savingCompleted = 0

    private let store: LibraryStore
    private let service: AutoTagService
    private let archived: ArchivedFilter
    private var activeTask: Task<Void, Never>?
    private var stopRequested = false

    init(store: LibraryStore, service: AutoTagService, archived: ArchivedFilter) {
        self.store = store
        self.service = service
        self.archived = archived
    }

    var totalCount: Int { entries.count }

    var generatedCount: Int {
        entries.filter {
            switch $0.phase {
            case .ready, .generationFailed, .saving, .saved, .unchanged, .saveFailed: true
            case .pending, .generating: false
            }
        }.count
    }

    var readyBookCount: Int { entries.filter(\.isReadyToSave).count }
    var readyTagCount: Int { entries.filter(\.isReadyToSave).reduce(0) { $0 + $1.selectedTags.count } }
    var savedCount: Int { entries.filter { $0.phase == .saved || $0.phase == .unchanged }.count }
    var failedSaveCount: Int { entries.filter(\.canRetrySave).count }

    var completionSummary: String {
        var parts: [String] = []
        let saved = entries.filter { $0.phase == .saved }.count
        let unchanged = entries.filter { $0.phase == .unchanged }.count
        let failed = failedSaveCount
        parts.append(saved == 1 ? "1 book tagged" : "\(saved) books tagged")
        if unchanged > 0 { parts.append("\(unchanged) already tagged") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: " · ")
    }

    /// Loads untagged books and begins on-device tag generation.
    func start() async {
        switch service.availability() {
        case .unavailable(let reason):
            stage = .unavailable(reason)
            return
        case .available:
            break
        }

        stage = .loading
        var query = BookQuery(sort: .dateAdded, ascending: false)
        query.filter.attention = AttentionScope(rule: .noTags)
        query.filter.archived = archived

        let ids = (try? store.bookIDs(matching: query)) ?? []
        var loaded: [BookEntry] = []
        loaded.reserveCapacity(ids.count)
        for bookID in ids {
            if let detail = try? store.bookDetail(id: bookID) {
                loaded.append(BookEntry(
                    id: detail.id,
                    input: AutoTagBookInput(detail: detail),
                    authorsText: detail.authors.map(\.name).joined(separator: ", ")
                ))
            }
        }
        entries = loaded
        guard !entries.isEmpty else {
            stage = .empty
            return
        }

        await runGeneration()
    }

    func stop() {
        stopRequested = true
        activeTask?.cancel()
    }

    func toggleTag(_ tagName: String, forBookID bookID: Int) {
        guard stage == .reviewing, let index = entries.firstIndex(where: { $0.id == bookID }) else { return }
        if entries[index].selected.contains(tagName) {
            entries[index].selected.remove(tagName)
        } else {
            entries[index].selected.insert(tagName)
        }
    }

    func toggleBook(_ bookID: Int) {
        guard stage == .reviewing, let index = entries.firstIndex(where: { $0.id == bookID }) else { return }
        if entries[index].selected.isEmpty {
            entries[index].selected = Set(entries[index].suggested.map(\.name))
        } else {
            entries[index].selected.removeAll()
        }
    }

    /// Saves tags for every book with selected suggestions.
    func applySelected() async {
        await runSave(indices: entries.indices.filter { entries[$0].isReadyToSave })
    }

    /// Retries books whose previous save failed.
    func retryFailed() async {
        await runSave(indices: entries.indices.filter { entries[$0].canRetrySave })
    }

    private func runGeneration() async {
        stage = .generating
        stopRequested = false

        let (topLibraryTags, initialLibraryTags) = AutoTagNormalizer.loadLibraryTags(from: store)
        let initialKeys = Set(initialLibraryTags.map(NameKey.key).filter { !$0.isEmpty })
        let initialFolded = Set(initialLibraryTags.map(NameKey.folded))
        // Accumulate accepted spellings across the batch so two books proposing the same new tag
        // in different casing never clash with CWA's case-insensitive rename check.
        var knownTags = initialLibraryTags
        var knownKeys = initialKeys

        let task = Task { @MainActor in
            for index in entries.indices {
                if stopRequested || Task.isCancelled { break }
                entries[index].phase = .generating
                let input = entries[index].input
                do {
                    let rawSuggestions = try await service.suggest(input, topLibraryTags, knownTags)
                    if stopRequested || Task.isCancelled {
                        entries[index].phase = .pending
                        break
                    }
                    let adjusted = rawSuggestions.map { tag -> SuggestedTag in
                        let inInitial = initialFolded.contains(NameKey.folded(tag.name))
                            || initialKeys.contains(NameKey.key(tag.name))
                        return SuggestedTag(name: tag.name, isExistingLibraryTag: inInitial)
                    }
                    for tag in adjusted {
                        let key = NameKey.key(tag.name)
                        if !key.isEmpty, !knownKeys.contains(key) {
                            knownKeys.insert(key)
                            knownTags.append(tag.name)
                        }
                    }
                    entries[index].suggested = adjusted
                    entries[index].selected = Set(adjusted.map(\.name))
                    entries[index].phase = .ready
                } catch is CancellationError {
                    entries[index].phase = .pending
                    break
                } catch {
                    entries[index].phase = .generationFailed(error.localizedDescription)
                }
            }
        }
        activeTask = task
        await task.value
        activeTask = nil
        stage = .reviewing
    }

    private func runSave(indices: [Int]) async {
        guard !indices.isEmpty else { return }
        stage = .saving
        stopRequested = false
        savingTotal = indices.count
        savingCompleted = 0

        let task = Task { @MainActor in
            for index in indices {
                if stopRequested || Task.isCancelled { break }
                entries[index].phase = .saving
                let entry = entries[index]
                let outcome = await service.saveTags(entry.id, entry.title, entry.selectedTags)
                switch outcome {
                case .succeeded:
                    entries[index].phase = .saved
                case .unchanged:
                    entries[index].phase = .unchanged
                case .refused(let message), .failed(let message):
                    entries[index].phase = .saveFailed(message)
                }
                savingCompleted += 1
            }
        }
        activeTask = task
        await task.value
        activeTask = nil
        stage = .finished
    }
}

/// Review-and-apply sheet for batch auto-tagging all untagged books on device.
struct BatchAutoTagSheet: View {
    @State var model: BatchAutoTagModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch model.stage {
                case .unavailable(let reason):
                    ContentUnavailableView {
                        Label("Apple Intelligence Unavailable", systemImage: "sparkles")
                    } description: {
                        Text(reason)
                    }
                    .accessibilityIdentifier("batchAutotag.unavailable")
                case .loading:
                    ProgressView("Loading untagged books…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .empty:
                    ContentUnavailableView {
                        Label("No Untagged Books", systemImage: "checkmark.seal")
                    } description: {
                        Text("Every book in this queue already has tags.")
                    }
                    .accessibilityIdentifier("batchAutotag.empty")
                case .generating, .reviewing, .saving, .finished:
                    bookList
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Auto-Tag Untagged")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.stage == .finished ? "Done" : "Cancel") {
                        model.stop()
                        dismiss()
                    }
                    .disabled(model.stage == .saving)
                    .accessibilityIdentifier("batchAutotag.close")
                }
            }
        }
        .interactiveDismissDisabled(model.stage == .saving)
        .task {
            await model.start()
        }
    }

    private var bookList: some View {
        List {
            if model.stage == .generating {
                Section {
                    HStack(spacing: 12) {
                        ProgressView(value: Double(model.generatedCount), total: Double(max(model.totalCount, 1))) {
                            Text("Suggesting tags: \(model.generatedCount) of \(model.totalCount)…")
                                .font(.subheadline)
                        }
                        Button("Stop") { model.stop() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("batchAutotag.stop")
                    }
                }
                .accessibilityIdentifier("batchAutotag.generatingBar")
            } else if model.stage == .saving {
                Section {
                    HStack(spacing: 12) {
                        ProgressView(value: Double(model.savingCompleted), total: Double(max(model.savingTotal, 1))) {
                            Text("Saving tags: \(model.savingCompleted) of \(model.savingTotal)…")
                                .font(.subheadline)
                        }
                        Button("Stop") { model.stop() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("batchAutotag.stop")
                    }
                }
                .accessibilityIdentifier("batchAutotag.savingBar")
            } else if model.stage == .finished {
                Section {
                    Label(model.completionSummary,
                          systemImage: model.failedSaveCount == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(model.failedSaveCount == 0 ? .green : .orange)
                        .accessibilityIdentifier("batchAutotag.summary")
                }
            }

            Section {
                ForEach(model.entries) { entry in
                    BatchBookRow(
                        entry: entry,
                        interactive: model.stage == .reviewing,
                        onToggleTag: { model.toggleTag($0, forBookID: entry.id) },
                        onToggleBook: { model.toggleBook(entry.id) }
                    )
                }
            } header: {
                if model.stage == .reviewing {
                    Text("Tap tags to include or exclude before saving")
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("batchAutotag.list")
        .safeAreaInset(edge: .bottom) {
            bottomBar
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        if model.stage == .reviewing {
            VStack(spacing: 8) {
                if let reason = app.writeBlockReason {
                    Label(reason, systemImage: app.writeBlockSymbol)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                let books = model.readyBookCount
                let tags = model.readyTagCount
                Button {
                    Task { await model.applySelected() }
                } label: {
                    Text(books == 0
                         ? "No Tags Selected"
                         : books == 1
                            ? "Save \(tags == 1 ? "1 Tag" : "\(tags) Tags") to 1 Book"
                            : "Save Tags to \(books) Books")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(books == 0 || app.writeBlockReason != nil)
                .accessibilityIdentifier("batchAutotag.apply")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        } else if model.stage == .finished {
            HStack(spacing: 10) {
                if model.failedSaveCount > 0 {
                    Button("Retry Failed (\(model.failedSaveCount))") {
                        Task { await model.retryFailed() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(app.writeBlockReason != nil)
                    .accessibilityIdentifier("batchAutotag.retry")
                }
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("batchAutotag.done")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }
}

private struct BatchBookRow: View {
    let entry: BatchAutoTagModel.BookEntry
    let interactive: Bool
    let onToggleTag: (String) -> Void
    let onToggleBook: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.headline)
                        .lineLimit(2)
                    if !entry.authorsText.isEmpty {
                        Text(entry.authorsText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !entry.hasDescription, entry.phase == .ready || entry.phase == .generating {
                        Text("No description — tagged from title and author")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                statusControl
            }

            if !entry.suggested.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(entry.suggested) { tag in
                        AutoTagChip(
                            tag: tag,
                            selected: entry.selected.contains(tag.name),
                            compact: true
                        ) {
                            onToggleTag(tag.name)
                        }
                        .disabled(!interactive)
                    }
                }
            }

            switch entry.phase {
            case .ready where entry.suggested.isEmpty:
                Text("No tags suggested.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .generationFailed(let message), .saveFailed(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            default:
                EmptyView()
            }
        }
        .padding(.vertical, 2)
        .accessibilityIdentifier("batchAutotag.book.\(entry.id)")
    }

    @ViewBuilder
    private var statusControl: some View {
        switch entry.phase {
        case .pending:
            Text("Waiting")
                .font(.caption)
                .foregroundStyle(.tertiary)
        case .generating, .saving:
            ProgressView()
                .controlSize(.small)
        case .ready where !entry.suggested.isEmpty && interactive:
            let included = !entry.selected.isEmpty
            Button(action: onToggleBook) {
                Image(systemName: included ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(included ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(included ? "Skip \(entry.title)" : "Include \(entry.title)")
        case .ready:
            EmptyView()
        case .saved:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel("Saved")
        case .unchanged:
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.secondary)
                .accessibilityLabel("Already tagged")
        case .generationFailed, .saveFailed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel("Failed")
        }
    }
}
