import LibraryStore
import Observation
import SwiftUI

/// Goes through one rule's books one at a time. The queue is the rule's books when the flow
/// starts (books that start matching later join the end); the live query decides what is
/// still open, so a book fixed anywhere (editor, Fetch Metadata, a sync) leaves the flow and
/// it moves on. Skip is for this session only; Dismiss is stored.
@MainActor
@Observable
final class AttentionFixModel: Identifiable {
    let rule: AttentionRule
    private(set) var queue: [Int] = []
    private(set) var open: Set<Int> = []
    private(set) var skipped: Set<Int> = []
    private(set) var fixed: [Int] = []
    private(set) var dismissed: [Int] = []
    /// The book that was just fixed (for a short confirmation).
    private(set) var lastFixed: Int?
    private(set) var hasLoaded = false

    nonisolated let id = UUID()
    private let store: LibraryStore
    private let query: BookQuery

    init(rule: AttentionRule, store: LibraryStore, archived: ArchivedFilter) {
        self.rule = rule
        self.store = store
        var query = BookQuery(sort: .dateAdded, ascending: false)
        query.filter.attention = AttentionScope(rule: rule)
        query.filter.archived = archived
        self.query = query
    }

    /// The book being looked at.
    var current: Int? { queue.first { open.contains($0) && !skipped.contains($0) } }

    var remaining: Int { queue.filter { open.contains($0) && !skipped.contains($0) }.count }

    var isFinished: Bool { hasLoaded && current == nil }

    /// "4 left · 2 fixed · 1 skipped"
    var progressText: String {
        var parts = ["\(remaining) left"]
        if !fixed.isEmpty { parts.append("\(fixed.count) fixed") }
        if !dismissed.isEmpty { parts.append("\(dismissed.count) dismissed") }
        if !skipped.isEmpty { parts.append("\(skipped.count) skipped") }
        return parts.joined(separator: " · ")
    }

    func run() async {
        do {
            for try await ids in store.observeBookIDs(matching: query) {
                update(ids)
            }
        } catch {}
    }

    /// A new value of the rule's open books.
    func update(_ ids: [Int]) {
        let previous = current
        open = Set(ids)
        if !hasLoaded {
            queue = ids
            hasLoaded = true
            return
        }
        let known = Set(queue)
        queue.append(contentsOf: ids.filter { !known.contains($0) })
        if let previous, !open.contains(previous), !dismissed.contains(previous) {
            fixed.append(previous)
            lastFixed = previous
        }
    }

    func skip() {
        guard let current else { return }
        skipped.insert(current)
        lastFixed = nil
    }

    func dismiss() {
        guard let current else { return }
        dismissed.append(current)
        lastFixed = nil
        try? store.dismissAttention(bookID: current, rule: rule)
    }

    /// Starts again with the skipped books.
    func revisitSkipped() {
        skipped = []
        lastFixed = nil
    }
}

struct AttentionFixView: View {
    @State var model: AttentionFixModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var presenter = EditingPresenter()
    @State private var detail = LiveQuery<BookDetail?>(nil)
    @State private var otherProblems: [AttentionRule] = []

    var body: some View {
        NavigationStack {
            Group {
                if !model.hasLoaded {
                    ProgressView()
                } else if let current = model.current {
                    bookPage(current)
                } else {
                    finished
                }
            }
            .navigationTitle(model.rule.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("fix.done")
                }
            }
        }
        .task { await model.run() }
        .task(id: model.current) {
            guard let current = model.current else { return }
            otherProblems = (try? app.store.attentionRules(forBookID: current, among: app.attention.enabledRules)
                .filter { $0 != model.rule }) ?? []
            await detail.follow(app.store.observeBookDetail(id: current))
        }
        .editingSheets(presenter, currentCover: detail.value?.item)
    }

    private func bookPage(_ id: Int) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                if let fixedID = model.lastFixed {
                    Label("Fixed — moved on to the next book.", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity)
                        .padding(10)
                        .background(.green.opacity(0.12), in: .rect(cornerRadius: 10))
                        .id(fixedID)
                        .accessibilityIdentifier("fix.fixedBanner")
                }
                Text(model.progressText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("fix.progress")
                if let book = detail.value, book.id == id {
                    VStack(spacing: 10) {
                        BookCoverView(book: book.item, width: 140, cornerRadius: 6)
                            .frame(width: 140)
                            .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                        Text(book.item.title)
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("fix.title")
                        if !book.authors.isEmpty {
                            Text(book.authors.map(\.name).joined(separator: ", "))
                                .foregroundStyle(.secondary)
                        }
                        Label(model.rule.shortProblem, systemImage: model.rule.systemImage)
                            .symbolVariant(.slash)
                            .foregroundStyle(.orange)
                            .font(.subheadline.weight(.semibold))
                        if !otherProblems.isEmpty {
                            Text("Also: " + otherProblems.map { $0.shortProblem.lowercased() }.joined(separator: ", "))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        NavigationLink("Open Book") { BookDetailScreen(bookID: id) }
                            .font(.footnote)
                    }
                    actions(book)
                } else {
                    ProgressView().frame(height: 200)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func actions(_ book: BookDetail) -> some View {
        let editing = EditingPresenter.Book(id: book.id, title: book.item.title, authors: book.authors.map(\.name),
                                            isbn: book.identifiers.first { $0.type.lowercased() == "isbn" }?.value)
        let canEdit = app.mayEditBooks && app.editor != nil
        return VStack(spacing: 10) {
            let primaryAutoTag = canEdit && model.rule == .noTags && app.autoTag != nil
            if primaryAutoTag {
                Button {
                    presenter.openAutoTag(book, app: app)
                } label: {
                    Label("Auto-Tag", systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("fix.autoTag")
            }
            if canEdit, app.metadataFetch != nil {
                if primaryAutoTag {
                    Button {
                        presenter.openFetch(editing, app: app)
                    } label: {
                        Label("Fetch Metadata", systemImage: "sparkle.magnifyingglass").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("fix.fetch")
                } else {
                    Button {
                        presenter.openFetch(editing, app: app)
                    } label: {
                        Label("Fetch Metadata", systemImage: "sparkle.magnifyingglass").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("fix.fetch")
                }
            }
            if canEdit {
                HStack(spacing: 10) {
                    Button {
                        presenter.openEditor(editing, app: app)
                    } label: {
                        Label("Edit", systemImage: "pencil").frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("fix.edit")
                    if model.rule == .noCover {
                        Button {
                            presenter.openCoverEditor(editing, app: app)
                        } label: {
                            Label("Cover", systemImage: "photo").frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("fix.cover")
                    } else if model.rule != .noTags, app.autoTag != nil {
                        Button {
                            presenter.openAutoTag(book, app: app)
                        } label: {
                            Label("Auto-Tag", systemImage: "sparkles").frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("fix.autoTag")
                    }
                }
                .buttonStyle(.bordered)
            } else {
                Text("Editing needs the edit permission on the server.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button {
                    withAnimation { model.skip() }
                } label: {
                    Label("Skip", systemImage: "forward").frame(maxWidth: .infinity)
                }
                .accessibilityHint("Leaves this book for later")
                .accessibilityIdentifier("fix.skip")
                Button {
                    withAnimation { model.dismiss() }
                } label: {
                    Label("Dismiss", systemImage: "eye.slash").frame(maxWidth: .infinity)
                }
                .accessibilityHint("Stops listing this book under \(model.rule.title)")
                .accessibilityIdentifier("fix.dismiss")
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
    }

    private var finished: some View {
        ContentUnavailableView {
            Label(model.skipped.isEmpty ? "All Done" : "End of the Queue", systemImage: "checkmark.seal")
        } description: {
            Text(model.progressText)
        } actions: {
            if !model.skipped.isEmpty {
                Button("Go Through Skipped Books") { model.revisitSkipped() }
                    .accessibilityIdentifier("fix.revisit")
            }
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
        .accessibilityIdentifier("fix.finished")
    }
}
