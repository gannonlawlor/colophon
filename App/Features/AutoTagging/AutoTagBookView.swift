import LibraryStore
import LibrarySync
import Observation
import SwiftUI

/// Drives on-device Apple Intelligence tag suggestions for a single book.
@MainActor
@Observable
final class AutoTagBookModel: Identifiable {
    enum State: Equatable {
        case unavailable(String)
        case generating
        case ready([SuggestedTag])
        case failed(String)
    }

    let input: AutoTagBookInput
    nonisolated var id: Int { input.bookID }

    private(set) var state: State = .generating
    private(set) var selected: Set<String> = []
    private(set) var isSaving = false
    private(set) var saveError: String?
    private(set) var didSave = false

    private let service: AutoTagService
    private let topLibraryTags: [String]
    private let allLibraryTags: [String]

    init(input: AutoTagBookInput, service: AutoTagService, topLibraryTags: [String], allLibraryTags: [String]) {
        self.input = input
        self.service = service
        self.topLibraryTags = topLibraryTags
        self.allLibraryTags = allLibraryTags
    }

    var suggestedTags: [SuggestedTag] {
        if case .ready(let tags) = state { return tags }
        return []
    }

    var selectedTags: [String] {
        suggestedTags.map(\.name).filter { selected.contains($0) }
    }

    func generate() async {
        saveError = nil
        switch service.availability() {
        case .unavailable(let reason):
            state = .unavailable(reason)
            return
        case .available:
            break
        }
        state = .generating
        do {
            let tags = try await service.suggest(input, topLibraryTags, allLibraryTags)
            guard !Task.isCancelled else { return }
            selected = Set(tags.map(\.name))
            state = .ready(tags)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }

    func toggle(_ tag: SuggestedTag) {
        guard !isSaving else { return }
        if selected.contains(tag.name) {
            selected.remove(tag.name)
        } else {
            selected.insert(tag.name)
        }
    }

    /// Saves the chosen tags through the verified save pipeline. Returns `true` on success.
    @discardableResult
    func apply() async -> Bool {
        let tags = selectedTags
        guard !tags.isEmpty, !isSaving else { return false }
        isSaving = true
        saveError = nil
        let outcome = await service.saveTags(input.bookID, input.title, tags)
        isSaving = false
        switch outcome {
        case .succeeded, .unchanged:
            didSave = true
            return true
        case .refused(let message), .failed(let message):
            saveError = message
            return false
        }
    }
}

/// Sheet for reviewing and adding on-device suggested tags to a single book.
struct AutoTagBookSheet: View {
    @State var model: AutoTagBookModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var runID = UUID()

    var body: some View {
        NavigationStack {
            Group {
                switch model.state {
                case .unavailable(let reason):
                    ContentUnavailableView {
                        Label("Apple Intelligence Unavailable", systemImage: "sparkles")
                    } description: {
                        Text(reason)
                    }
                    .accessibilityIdentifier("autotag.unavailable")
                case .generating:
                    VStack(spacing: 14) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Suggesting tags on device…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(model.input.title)
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("autotag.loading")
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Could Not Suggest Tags", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { runID = UUID() }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("autotag.retry")
                    }
                    .accessibilityIdentifier("autotag.error")
                case .ready(let tags):
                    readyContent(tags)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Auto-Tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.isSaving)
                        .accessibilityIdentifier("autotag.cancel")
                }
                if case .ready = model.state {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            runID = UUID()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(model.isSaving)
                        .accessibilityLabel("Suggest Again")
                        .accessibilityIdentifier("autotag.regenerate")
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.isSaving)
        .task(id: runID) {
            await model.generate()
        }
    }

    @ViewBuilder
    private func readyContent(_ tags: [SuggestedTag]) -> some View {
        if tags.isEmpty {
            ContentUnavailableView {
                Label("No New Tags Suggested", systemImage: "tag")
            } description: {
                Text("Apple Intelligence didn’t find additional tags beyond what this book already has.")
            } actions: {
                Button("Suggest Again") { runID = UUID() }
                    .buttonStyle(.bordered)
            }
            .accessibilityIdentifier("autotag.empty")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.input.title)
                            .font(.headline)
                        if !model.input.authors.isEmpty {
                            Text(model.input.authors.joined(separator: ", "))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !model.input.hasDescription {
                        Label("No description stored — suggestions are based on title and author. Fetching metadata first can improve results.",
                              systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12))
                            .accessibilityIdentifier("autotag.noDescriptionNote")
                    }

                    DetailCard("Suggested Tags") {
                        FlowLayout(spacing: 8) {
                            ForEach(tags) { tag in
                                let chosen = model.selected.contains(tag.name)
                                AutoTagChip(tag: tag, selected: chosen) {
                                    model.toggle(tag)
                                }
                            }
                        }
                        Text("Tap a tag to include or exclude it. Tags marked “New” will be added to your library.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }

                    if !model.input.existingTags.isEmpty {
                        DetailCard("Already on This Book") {
                            FlowLayout(spacing: 6) {
                                ForEach(model.input.existingTags, id: \.self) { tag in
                                    Text(tag)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(Color(.tertiarySystemFill), in: .capsule)
                                }
                            }
                        }
                    }

                    if let error = model.saveError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.red.opacity(0.1), in: .rect(cornerRadius: 12))
                            .accessibilityIdentifier("autotag.saveError")
                    }
                }
                .padding(16)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let reason = app.writeBlockReason {
                        Label(reason, systemImage: app.writeBlockSymbol)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    let count = model.selectedTags.count
                    Button {
                        Task {
                            if await model.apply() { dismiss() }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if model.isSaving {
                                ProgressView().tint(.white)
                            }
                            Text(count == 0 ? "Select Tags to Add" : count == 1 ? "Add 1 Tag" : "Add \(count) Tags")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(count == 0 || model.isSaving || app.writeBlockReason != nil)
                    .accessibilityIdentifier("autotag.apply")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
    }
}

/// Selectable tag pill shared by the single-book and batch auto-tag sheets.
struct AutoTagChip: View {
    let tag: SuggestedTag
    let selected: Bool
    var compact: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(compact ? .caption2 : .caption)
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                Text(tag.name)
                    .font(compact ? .caption : .subheadline)
                    .foregroundStyle(selected ? .primary : .secondary)
                if !tag.isExistingLibraryTag {
                    Text("New")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(selected ? .orange : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background((selected ? Color.orange : Color.secondary).opacity(0.14), in: .capsule)
                }
            }
            .padding(.horizontal, compact ? 9 : 11)
            .padding(.vertical, compact ? 5 : 7)
            .background(
                selected ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                in: .capsule
            )
            .overlay(
                Capsule().strokeBorder(selected ? Color.accentColor.opacity(0.45) : .clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tag.isExistingLibraryTag ? tag.name : "\(tag.name), new tag")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("autotag.chip.\(tag.name)")
    }
}
