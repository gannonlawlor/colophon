#if SHELFMARK
import Foundation
import Observation
import SwiftUI

/// Active, completed and failed downloads. Polls while visible.
struct ShelfmarkDownloadsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let downloads = app.shelfmark.downloads
        List {
            if let error = downloads.lastError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("shelfmark.downloads.error")
                }
            }
            if !downloads.active.isEmpty {
                Section("Active") {
                    ForEach(downloads.active) { task in ShelfmarkDownloadRow(task: task) }
                }
            }
            let finished = downloads.finished
            let completed = finished.filter { $0.state == .complete }
            let failed = finished.filter { $0.state != .complete }
            if !completed.isEmpty {
                Section("Completed") {
                    ForEach(completed) { task in ShelfmarkDownloadRow(task: task) }
                }
            }
            if !failed.isEmpty {
                Section("Failed or Cancelled") {
                    ForEach(failed) { task in ShelfmarkDownloadRow(task: task) }
                }
            }
        }
        .accessibilityIdentifier("shelfmark.downloads.list")
        .overlay {
            if downloads.activity != nil, downloads.tasks.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                       description: Text("Downloads you start from Shelfmark appear here."))
                    .accessibilityIdentifier("shelfmark.downloads.empty")
            } else if downloads.activity == nil, downloads.lastError == nil {
                ProgressView()
            }
        }
        .navigationTitle("Downloads")
        .toolbar {
            if !downloads.finished.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Clear Finished") { Task { await downloads.clearFinished() } }
                        .accessibilityIdentifier("shelfmark.downloads.clear")
                }
            }
        }
        .refreshable { await downloads.pollOnce() }
        .onAppear { downloads.viewAppeared() }
        .onDisappear { downloads.viewDisappeared() }
    }
}

struct ShelfmarkDownloadRow: View {
    let task: ShelfmarkDownload
    @Environment(AppModel.self) private var app

    var body: some View {
        let downloads = app.shelfmark.downloads
        let busy = downloads.busy.contains(task.id)
        HStack(alignment: .top, spacing: 12) {
            ShelfmarkCover(url: task.preview, title: task.title, authors: task.author ?? "")
                .frame(width: 40, height: 60)
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title).font(.headline).lineLimit(2)
                if let author = task.author { Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                HStack(spacing: 6) {
                    Text(task.state.displayName)
                        .font(.caption.bold())
                        .foregroundStyle(color)
                        .accessibilityIdentifier("shelfmark.download.state")
                    if let source = task.sourceDisplayName ?? task.source { Text(source).font(.caption).foregroundStyle(.secondary) }
                    if let format = task.format { Text(format.uppercased()).font(.caption).foregroundStyle(.secondary) }
                }
                if task.state == .downloading || (task.state.isActive && task.progress > 0) {
                    ProgressView(value: task.progress, total: 100)
                        .accessibilityLabel("Progress")
                        .accessibilityValue("\(Int(task.progress)) percent")
                }
                if task.state == .complete, let item = app.shelfmark.handoff.importState(taskID: task.id) {
                    ShelfmarkImportStateLabel(item: item)
                }
                // Speed, ETA, the step being tried, or the failure reason: as the server says it.
                if let message = task.statusMessage, !message.isEmpty, message.lowercased() != task.state.rawValue {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(task.state == .error ? Color.red : Color.secondary)
                        .accessibilityIdentifier("shelfmark.download.message")
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shelfmark.download")
        .swipeActions {
            if task.state.isActive {
                Button("Cancel", role: .destructive) { Task { await downloads.cancel(task) } }
            } else if task.retryAvailable {
                Button("Retry") { Task { await downloads.retry(task) } }.tint(.blue)
            }
        }
        .contextMenu {
            if task.state.isActive {
                Button("Cancel Download", systemImage: "xmark.circle", role: .destructive) { Task { await downloads.cancel(task) } }
            }
            if task.state.isTerminal, task.retryAvailable {
                Button("Retry", systemImage: "arrow.clockwise") { Task { await downloads.retry(task) } }
            }
        }
        .overlay(alignment: .trailing) {
            if busy { ProgressView() }
        }
    }

    private var color: Color {
        switch task.state {
        case .complete: .green
        case .error: .red
        case .cancelled: .secondary
        default: .accentColor
        }
    }
}

/// Where a completed download is on its way into the library (the hand-off's watch).
struct ShelfmarkImportStateLabel: View {
    let item: ShelfmarkImportWatchItem

    var body: some View {
        Group {
            switch item.state {
            case .waiting:
                Label("Downloaded, waiting for the library to import", systemImage: "hourglass")
            case .arrived:
                Label("In your library", systemImage: "checkmark.circle")
            case .gaveUp:
                Label("Not in your library yet; stopped checking", systemImage: "exclamationmark.circle")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("shelfmark.download.import")
    }
}

/// The user's requests; for admins also the pending requests of everyone, with approve and deny.
@MainActor
@Observable
final class ShelfmarkRequestsModel {
    private(set) var mine: [ShelfmarkRequest] = []
    private(set) var pending: [ShelfmarkRequest] = []
    private(set) var error: String?
    private(set) var loaded = false
    private(set) var busy: Set<Int> = []
    private let client: ShelfmarkClient
    let isAdmin: Bool

    init(client: ShelfmarkClient, isAdmin: Bool) {
        self.client = client
        self.isAdmin = isAdmin
    }

    func load() async {
        do {
            if isAdmin {
                pending = try await client.adminRequests(status: .pending)
            }
            // The API key acts as the admin and has no own requests list worth showing.
            mine = (try? await client.myRequests()) ?? []
            error = nil
        } catch {
            self.error = ShelfmarkCenter.message(for: error)
        }
        loaded = true
    }

    func cancel(_ request: ShelfmarkRequest) async { await act(request.id) { _ = try await $0.cancelRequest(id: request.id) } }
    func approve(_ request: ShelfmarkRequest, manually: Bool = false) async {
        await act(request.id) { _ = try await $0.fulfilRequest(id: request.id, with: manually ? .manual : .asRequested) }
    }
    func deny(_ request: ShelfmarkRequest, note: String?) async {
        await act(request.id) { _ = try await $0.rejectRequest(id: request.id, adminNote: note) }
    }

    private func act(_ id: Int, _ action: @escaping @Sendable (ShelfmarkClient) async throws -> Void) async {
        busy.insert(id)
        defer { busy.remove(id) }
        do {
            try await action(client)
            error = nil
        } catch {
            self.error = ShelfmarkCenter.message(for: error)
        }
        await load()
    }
}

struct ShelfmarkRequestsView: View {
    @Environment(AppModel.self) private var app
    @State private var model: ShelfmarkRequestsModel?
    @State private var denying: ShelfmarkRequest?
    @State private var denyNote = ""

    var body: some View {
        Group {
            if let model {
                list(model)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Requests")
        .task {
            if model == nil, let client = app.shelfmark.client {
                model = ShelfmarkRequestsModel(client: client, isAdmin: app.shelfmark.capabilities?.canReviewRequests == true)
            }
            await model?.load()
        }
        .alert("Decline this request?", isPresented: Binding(get: { denying != nil }, set: { if !$0 { denying = nil } }),
               presenting: denying) { request in
            TextField("Reason (optional)", text: $denyNote)
            Button("Decline", role: .destructive) {
                let note = denyNote
                denyNote = ""
                Task { await model?.deny(request, note: note.isEmpty ? nil : note) }
            }
            Button("Cancel", role: .cancel) { denyNote = "" }
        }
    }

    private func list(_ model: ShelfmarkRequestsModel) -> some View {
        List {
            if let error = model.error {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            if model.isAdmin {
                Section {
                    if model.pending.isEmpty, model.loaded {
                        Text("No requests are waiting.").foregroundStyle(.secondary)
                            .accessibilityIdentifier("shelfmark.requests.noPending")
                    }
                    ForEach(model.pending) { request in
                        ShelfmarkRequestRow(request: request, showsUser: true)
                            .overlay(alignment: .trailing) { if model.busy.contains(request.id) { ProgressView() } }
                            .swipeActions(edge: .leading) {
                                if request.level == .release {
                                    Button("Approve") { Task { await model.approve(request) } }.tint(.green)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button("Decline", role: .destructive) { denying = request }
                            }
                            .contextMenu { approveActions(request, model: model) }
                    }
                } header: {
                    Text("Waiting for Approval")
                } footer: {
                    Text("Approve or decline other users' requests. A book request needs a release chosen, or approval without a download.")
                }
            }
            Section("Your Requests") {
                if model.mine.isEmpty, model.loaded {
                    Text("You have not requested anything.").foregroundStyle(.secondary)
                        .accessibilityIdentifier("shelfmark.requests.none")
                }
                ForEach(model.mine) { request in
                    ShelfmarkRequestRow(request: request, showsUser: false)
                        .swipeActions {
                            if request.status == .pending {
                                Button("Cancel Request", role: .destructive) { Task { await model.cancel(request) } }
                            }
                        }
                }
            }
        }
        .refreshable { await model.load() }
        .accessibilityIdentifier("shelfmark.requests.list")
    }

    @ViewBuilder private func approveActions(_ request: ShelfmarkRequest, model: ShelfmarkRequestsModel) -> some View {
        if request.level == .release {
            Button("Approve", systemImage: "checkmark") { Task { await model.approve(request) } }
        } else if let provider = request.bookProvider, let providerID = request.bookProviderID,
                  app.shelfmark.capabilities?.enabledSources().isEmpty == false {
            NavigationLink {
                ShelfmarkReleasesScreen(
                    book: ShelfmarkBook(provider: provider, providerID: providerID, title: request.title,
                                        authors: request.author.map { [$0] } ?? []),
                    purpose: .fulfil(requestID: request.id))
            } label: {
                Label("Choose a Release…", systemImage: "list.bullet.rectangle")
            }
        }
        if request.level == .book {
            Button("Approve Without Download", systemImage: "checkmark.seal") { Task { await model.approve(request, manually: true) } }
        }
        Button("Decline…", systemImage: "xmark", role: .destructive) { denying = request }
    }
}

struct ShelfmarkRequestRow: View {
    let request: ShelfmarkRequest
    let showsUser: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ShelfmarkCover(url: request.preview, title: request.title, authors: request.author ?? "")
                .frame(width: 40, height: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(request.title).font(.headline).lineLimit(2)
                if let author = request.author { Text(author).font(.subheadline).foregroundStyle(.secondary) }
                HStack(spacing: 6) {
                    Text(request.status.displayName).font(.caption.bold()).foregroundStyle(statusColor)
                        .accessibilityIdentifier("shelfmark.request.status")
                    Text(request.level == .release ? "This release" : "Any release").font(.caption).foregroundStyle(.secondary)
                    if showsUser, let user = request.username { Text("by \(user)").font(.caption).foregroundStyle(.secondary) }
                }
                if let delivery = request.delivery {
                    Text("Download: \(delivery.displayName)").font(.caption).foregroundStyle(.secondary)
                }
                if let reason = request.lastFailureReason { Text(reason).font(.caption).foregroundStyle(.red) }
                if let note = request.note { Text("“\(note)”").font(.caption).italic() }
                if let adminNote = request.adminNote { Text("Admin: \(adminNote)").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shelfmark.request")
    }

    private var statusColor: Color {
        switch request.status {
        case .fulfilled: .green
        case .rejected: .red
        case .pending: .orange
        default: .secondary
        }
    }
}

// MARK: - Notices

extension View {
    /// The hand-off notices ("… is in your library") over the whole app.
    func shelfmarkNotices() -> some View {
        modifier(ShelfmarkNoticeOverlay())
    }
}

private struct ShelfmarkNoticeOverlay: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var presenter = EditingPresenter()

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if app.shelfmark.isConfigured, let notice = app.shelfmark.handoff.current {
                    ShelfmarkNoticeCard(notice: notice, onFetchMetadata: { bookID in fetch(bookID) })
                        .padding(.horizontal)
                        .padding(.bottom, 60)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.default, value: app.shelfmark.handoff.notices)
            .editingSheets(presenter, currentCover: nil)
    }

    private func fetch(_ bookID: Int) {
        guard let detail = try? app.store.bookDetail(id: bookID) else { return }
        presenter.openFetch(EditingPresenter.Book(id: bookID, title: detail.item.title, authors: detail.authors.map(\.name)), app: app)
    }
}

private struct ShelfmarkNoticeCard: View {
    let notice: ShelfmarkHandoff.Notice
    let onFetchMetadata: (Int) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let handoff = app.shelfmark.handoff
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Image(systemName: icon).foregroundStyle(iconColor).font(.title3)
                Text(text).font(.subheadline)
                    .accessibilityIdentifier("shelfmark.notice.text")
                Spacer(minLength: 0)
                Button {
                    handoff.dismiss(notice.id)
                } label: {
                    Image(systemName: "xmark").font(.caption.bold())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("shelfmark.notice.dismiss")
            }
            if case .gaveUp = notice.kind {
                Button("Check Again") { handoff.checkAgain(notice.id) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("shelfmark.notice.checkAgain")
            }
            if case .arrived(let bookID, let needsAttention) = notice.kind {
                HStack {
                    Button("Open Book") { handoff.openBook(notice) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("shelfmark.notice.openBook")
                    if needsAttention, app.mayEditBooks {
                        Button("Fetch Metadata") {
                            handoff.dismiss(notice.id)
                            onFetchMetadata(bookID)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("shelfmark.notice.fetchMetadata")
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: 500)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .shadow(radius: 8, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelfmark.notice")
    }

    private var text: String {
        switch notice.kind {
        case .waitingForImport: "“\(notice.title)” downloaded, waiting for the library to import it. This can take several minutes; Colophon keeps checking."
        case .arrived(_, let attention): "“\(notice.title)” is in your library." + (attention ? " Some of its metadata is missing." : "")
        case .gaveUp(let minutes): "“\(notice.title)” downloaded, but it hasn’t reached your library after \(minutes) minutes, so Colophon stopped checking. The server may be holding it (a scan, or an import problem): check Shelfmark’s incoming folder and the library’s import log. If it arrives later, it appears after a sync."
        case .failed(let reason): "“\(notice.title)” could not be downloaded: \(reason)"
        }
    }

    private var icon: String {
        switch notice.kind {
        case .waitingForImport: "hourglass"
        case .arrived: "checkmark.circle.fill"
        case .gaveUp: "exclamationmark.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var iconColor: Color {
        switch notice.kind {
        case .arrived: .green
        case .failed: .red
        case .gaveUp: .orange
        default: .accentColor
        }
    }
}
#endif
