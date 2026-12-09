import CWAClient
import LibraryStore
import LibrarySync
import Observation
import SwiftUI

/// What the Send To sheet knows about the books and the share downloads.
@MainActor
@Observable
final class SendToModel {
    enum ShareState: Equatable {
        case idle
        case downloading(done: Int, total: Int, fraction: Double?)
        case ready([URL])
        case failed(String)
    }

    /// Books shared at once at most (each is downloaded first).
    static let shareLimit = 10
    /// Above this total the share asks first.
    static let sizeWarningBytes: Int64 = 100 * 1024 * 1024

    let bookIDs: [Int]
    private(set) var books: [BookDetail] = []
    private(set) var loaded = false
    private(set) var share: ShareState = .idle
    /// The e-reader send of a single book in progress, then its record (followed in the history).
    private(set) var ereaderSending = false
    private(set) var ereaderRecordID: UUID?
    /// The formats the server offers for a single book (only read when there is a real choice).
    private(set) var ereaderOptions: [EReaderSendOption] = []
    private(set) var koboMessage: String?
    private var shareTask: Task<Void, Never>?

    init(bookIDs: [Int]) {
        self.bookIDs = bookIDs
    }

    var isBulk: Bool { bookIDs.count > 1 }

    /// Reads the books from the index; books whose formats were never loaded are refreshed
    /// (within the share limit, which is the only place formats matter for several books).
    func load(app: AppModel) async {
        books = bookIDs.compactMap { try? app.store.bookDetail(id: $0) }
        if bookIDs.count <= Self.shareLimit, let actions = app.detailActions {
            for book in books where book.formats.isEmpty && book.enrichment.detailsAt == nil {
                try? await actions.refreshDetails(book.id, book.item.uuid)
            }
            books = bookIDs.compactMap { try? app.store.bookDetail(id: $0) }
        }
        if !isBulk, let id = bookIDs.first, let service = app.send.service,
           let page = try? await service.sendPage(id) {
            ereaderOptions = page.options
        }
        loaded = true
    }

    // MARK: - Share

    /// The format shared for each book and its approximate size.
    var shareFiles: [(book: BookDetail, format: String, size: Int64?)] {
        books.compactMap { book in
            guard let format = SendFormatPolicy.bestForSharing(book.formats.map(\.format)) else { return nil }
            return (book, format, book.formats.first { $0.format == format }?.size)
        }
    }

    var shareBytes: Int64 { shareFiles.compactMap(\.size).reduce(0, +) }

    func shareUnavailable(canDownload: Bool) -> SendUnavailableReason? {
        if !canDownload { return .noDownloadPermission }
        if bookIDs.count > Self.shareLimit { return .tooManyBooks(limit: Self.shareLimit) }
        if loaded, shareFiles.isEmpty { return .noFile }
        return nil
    }

    var shareSummary: String {
        let files = shareFiles
        let size = shareBytes > 0 ? " · about \(shareBytes.formatted(.byteCount(style: .file)))" : ""
        if !isBulk, let only = files.first { return "\(only.format)\(size)" }
        let missing = books.count - files.count
        let skipped = missing > 0 ? " · \(missing) without a file" : ""
        return "\(files.count) books\(size)\(skipped)"
    }

    func startShare(app: AppModel) {
        guard let actions = app.detailActions, shareTask == nil else { return }
        let files = shareFiles
        share = .downloading(done: 0, total: files.count, fraction: nil)
        shareTask = Task { [weak self] in
            var urls: [URL] = []
            for (index, file) in files.enumerated() {
                do {
                    let url = try await actions.download(file.book.id, file.format, file.book.item.title) { received, expected in
                        let fraction = expected.flatMap { $0 > 0 ? min(1, Double(received) / Double($0)) : nil }
                        Task { @MainActor in self?.progress(done: index, total: files.count, fraction: fraction) }
                    }
                    urls.append(url)
                } catch {
                    Self.remove(urls)
                    self?.share = Task.isCancelled ? .idle : .failed("Download failed: \(AppModel.message(for: error))")
                    self?.shareTask = nil
                    return
                }
            }
            self?.share = .ready(urls)
            self?.shareTask = nil
        }
    }

    private func progress(done: Int, total: Int, fraction: Double?) {
        guard case .downloading = share else { return }
        share = .downloading(done: done, total: total, fraction: fraction)
    }

    func cancelShare() {
        shareTask?.cancel()
        shareTask = nil
        share = .idle
    }

    /// The share sheet closed: record what was shared and remove the temporary files.
    func finishShare(completed: Bool, app: AppModel) {
        guard case .ready(let urls) = share else { return }
        if completed {
            for file in shareFiles {
                app.send.remember(SendRecord(bookID: file.book.id, title: file.book.item.title, destination: .share,
                                             format: file.format, state: .shared))
            }
        }
        Self.remove(urls)
        share = .idle
    }

    nonisolated private static func remove(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    func dismissShareError() {
        if case .failed = share { share = .idle }
    }

    // MARK: - E-reader and Kobo (one book)

    var ereaderNeedsChoice: Bool { SendFormatPolicy.eReaderNeedsChoice(ereaderOptions) }

    func sendToEReader(app: AppModel, option: EReaderSendOption?) async {
        guard let book = books.first, !ereaderSending else { return }
        ereaderSending = true
        let record = await app.send.sendToEReader(bookID: book.id, title: book.item.title, option: option)
        ereaderRecordID = record.id
        ereaderSending = false
    }

    func addToKobo(app: AppModel, shelf: ShelfSummary) async {
        guard let book = books.first, let editor = app.shelfEditor else { return }
        do {
            let result = try await editor.add(bookID: book.id, toShelf: shelf)
            koboMessage = result == .alreadyInState
                ? "Already on “\(shelf.name)”; it syncs at your Kobo’s next sync."
                : "Added to “\(shelf.name)”; it syncs at your Kobo’s next sync."
            app.send.remember(SendRecord(bookID: book.id, title: book.item.title, destination: .kobo,
                                         format: nil, state: .addedToKoboShelf(shelf.name)))
        } catch {
            koboMessage = "Couldn’t add to “\(shelf.name)”: \(AppModel.message(for: error))"
        }
    }
}

/// Send To for one book or a selection: Apple Books or another app (share sheet), the account's
/// e-reader by e-mail (the server sends it), and Kobo (a Kobo-sync shelf; hidden when the server
/// has no Kobo sync). Destinations that cannot be used are shown disabled with the reason.
struct SendToSheet: View {
    let bookIDs: [Int]
    /// For several books, e-reader and Kobo sends run as a bulk job: the sheet hands the action
    /// back and closes, and the caller confirms and starts it.
    var onBulkAction: ((BulkAction) -> Void)?

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: SendToModel
    @State private var confirmingLargeShare = false

    init(bookIDs: [Int], onBulkAction: ((BulkAction) -> Void)? = nil) {
        self.bookIDs = bookIDs
        self.onBulkAction = onBulkAction
        _model = State(initialValue: SendToModel(bookIDs: bookIDs))
    }

    private var canDownload: Bool { app.serverInfo?.permissions.canDownload != false }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    shareRow
                    ereaderRow
                    if let kobo = app.send.kobo {
                        koboRow(kobo)
                    }
                } footer: {
                    if let error = app.send.settingsError {
                        Text("Couldn’t read your send settings: \(error)")
                    }
                }
                RecentSendsSection(limit: 5)
            }
            .navigationTitle(model.isBulk ? "Send \(bookIDs.count) Books" : "Send To")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("send.close")
                }
            }
            .task {
                await app.send.loadSettings()
                await model.load(app: app)
            }
            .confirmationDialog("Download about \(model.shareBytes.formatted(.byteCount(style: .file)))?",
                                isPresented: $confirmingLargeShare, titleVisibility: .visible) {
                Button("Download and Share") { model.startShare(app: app) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The files are downloaded to this device first, then handed to the app you choose.")
            }
            .sheet(isPresented: Binding(
                get: { if case .ready = model.share { true } else { false } },
                set: { if !$0 { model.finishShare(completed: false, app: app) } }
            )) {
                if case .ready(let urls) = model.share {
                    ShareSheet(items: urls) { completed in
                        model.finishShare(completed: completed, app: app)
                    }
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
                }
            }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private var shareRow: some View {
        let unavailable = model.shareUnavailable(canDownload: canDownload)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if model.shareBytes > SendToModel.sizeWarningBytes {
                    confirmingLargeShare = true
                } else {
                    model.startShare(app: app)
                }
            } label: {
                DestinationLabel(title: "Apple Books or Another App", systemImage: "square.and.arrow.up",
                                 detail: model.loaded ? model.shareSummary : nil, reason: unavailable?.message)
            }
            .disabled(unavailable != nil || !model.loaded || model.share != .idle)
            .accessibilityIdentifier("send.share")
            switch model.share {
            case .downloading(let done, let total, let fraction):
                HStack {
                    ProgressView(value: fraction ?? 0) {
                        Text(total > 1 ? "Downloading \(done + 1) of \(total)…" : "Downloading…").font(.footnote)
                    }
                    Button("Cancel", role: .cancel) { model.cancelShare() }.font(.footnote)
                }
                .accessibilityIdentifier("send.shareProgress")
            case .failed(let message):
                HStack(alignment: .firstTextBaseline) {
                    Label(message, systemImage: "exclamationmark.triangle").font(.footnote)
                    Spacer()
                    Button("OK") { model.dismissShareError() }.font(.footnote)
                }
                .accessibilityIdentifier("send.shareError")
            case .idle, .ready:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var ereaderRow: some View {
        let unavailable = app.send.eReaderUnavailable(canDownload: canDownload)
            ?? (model.loaded && !model.isBulk && model.ereaderOptions.isEmpty && app.send.service != nil ? .noEReaderFormat : nil)
        let addresses = app.send.settings?.ereaderAddresses ?? []
        let detail = addresses.isEmpty ? nil : ["By e-mail to \(addresses.joined(separator: ", "))", app.send.eReaderMailWarning]
            .compactMap { $0 }.joined(separator: ". ")
        VStack(alignment: .leading, spacing: 6) {
            if model.ereaderNeedsChoice, unavailable == nil {
                Menu {
                    ForEach(model.ereaderOptions, id: \.self) { option in
                        Button(option.label) { Task { await model.sendToEReader(app: app, option: option) } }
                    }
                } label: {
                    DestinationLabel(title: "E-reader", systemImage: "envelope", detail: detail, reason: nil)
                }
                .disabled(model.ereaderSending)
                .accessibilityIdentifier("send.ereader")
            } else {
                Button {
                    if model.isBulk {
                        handBack(.sendToEReader)
                    } else {
                        Task { await model.sendToEReader(app: app, option: nil) }
                    }
                } label: {
                    DestinationLabel(title: "E-reader", systemImage: "envelope", detail: detail, reason: unavailable?.message)
                }
                .disabled(unavailable != nil || app.send.settings == nil || model.ereaderSending)
                .accessibilityIdentifier("send.ereader")
            }
            if unavailable == .smtpNotConfigured || unavailable == .mailAndAddressMissing {
                Button("Check Again") { Task { await app.send.recheckSMTP() } }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("send.recheck")
            }
            if model.ereaderSending {
                ProgressView { Text("Asking the server…").font(.footnote) }
                    .accessibilityIdentifier("send.ereaderProgress")
            } else if let id = model.ereaderRecordID, let record = app.send.history.first(where: { $0.id == id }) {
                SendStateLabel(record: record, addresses: addresses)
                    .accessibilityIdentifier("send.ereaderStatus")
            }
        }
    }

    @ViewBuilder
    private func koboRow(_ kobo: Result<[ShelfSummary], SendCenter.KoboUnavailable>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch kobo {
            case .failure(let unavailable):
                DestinationLabel(title: "Kobo", systemImage: "book.closed", detail: nil, reason: unavailable.reason.message)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("send.kobo")
            case .success(let shelves):
                if shelves.count == 1, let shelf = shelves.first {
                    Button {
                        sendToKobo(shelf)
                    } label: {
                        DestinationLabel(title: "Kobo", systemImage: "book.closed", detail: "Adds to “\(shelf.name)”, which syncs to your Kobo", reason: nil)
                    }
                    .accessibilityIdentifier("send.kobo")
                } else {
                    Menu {
                        ForEach(shelves) { shelf in
                            Button(shelf.name) { sendToKobo(shelf) }
                        }
                    } label: {
                        DestinationLabel(title: "Kobo", systemImage: "book.closed", detail: "Choose a shelf that syncs to your Kobo", reason: nil)
                    }
                    .accessibilityIdentifier("send.kobo")
                }
            }
            if let message = model.koboMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("send.koboStatus")
            }
        }
    }

    private func sendToKobo(_ shelf: ShelfSummary) {
        if model.isBulk {
            handBack(.addToShelf(serverID: shelf.serverID, name: shelf.name))
        } else {
            Task { await model.addToKobo(app: app, shelf: shelf) }
        }
    }

    private func handBack(_ action: BulkAction) {
        onBulkAction?(action)
        dismiss()
    }
}

/// A destination's title, what it will do, and why it cannot be used.
private struct DestinationLabel: View {
    let title: String
    let systemImage: String
    let detail: String?
    let reason: String?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(reason == nil ? .primary : .secondary)
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                if let reason {
                    Text(reason).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } icon: {
            Image(systemName: systemImage)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A send's state in words.
struct SendStateLabel: View {
    let record: SendRecord
    var addresses: [String] = []

    var body: some View {
        let (text, image, color) = Self.describe(record, addresses: addresses)
        Label(text, systemImage: image)
            .font(.footnote)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func describe(_ record: SendRecord, addresses: [String] = []) -> (String, String, Color) {
        switch record.state {
        case .shared: return ("Shared\(record.format.map { " (\($0))" } ?? "")", "square.and.arrow.up", .secondary)
        case .queued:
            let to = addresses.isEmpty ? "" : " for \(addresses.joined(separator: ", "))"
            return ("Queued\(to); the server is sending it…", "clock", .secondary)
        case .sent: return ("Sent by the server\(record.format.map { " (\($0))" } ?? "")", "checkmark.circle", .green)
        case .refused(let message): return ("Not sent: \(message)", "exclamationmark.triangle", .orange)
        case .failed(let message): return ("Failed: \(message)", "xmark.octagon", .red)
        case .addedToKoboShelf(let shelf): return ("Added to “\(shelf)” for Kobo sync", "book.closed", .secondary)
        }
    }
}

/// The latest sends (local history).
struct RecentSendsSection: View {
    var limit: Int?
    @Environment(AppModel.self) private var app

    var body: some View {
        let history = app.send.history
        let shown = limit.map { Array(history.prefix($0)) } ?? history
        Section {
            if shown.isEmpty {
                Text("Nothing sent yet.").foregroundStyle(.secondary)
                    .accessibilityIdentifier("send.recentEmpty")
            }
            ForEach(shown) { record in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(record.title).lineLimit(2)
                        Spacer()
                        Text(record.date, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(Self.destination(record)).font(.caption).foregroundStyle(.secondary)
                    SendStateLabel(record: record)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("send.recent.row")
            }
        } header: {
            HStack {
                Text("Recent Sends")
                Spacer()
                if !history.isEmpty, limit == nil {
                    Button("Clear") { app.send.clearHistory() }
                        .font(.footnote)
                        .accessibilityIdentifier("send.clearHistory")
                }
            }
        }
    }

    static func destination(_ record: SendRecord) -> String {
        switch record.destination {
        case .share: "Apple Books or another app"
        case .ereader: "E-reader"
        case .kobo: "Kobo"
        }
    }
}

/// Settings → Recent Sends.
struct RecentSendsScreen: View {
    var body: some View {
        List {
            RecentSendsSection()
        }
        .navigationTitle("Recent Sends")
        .accessibilityIdentifier("send.recentScreen")
    }
}
