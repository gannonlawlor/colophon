#if SHELFMARK
import Foundation
import Observation
import SwiftUI

/// What choosing a release (or requesting a book) did.
enum ShelfmarkAcquisition: Equatable {
    /// Queued; the downloads poller follows it.
    case queued(taskID: String)
    /// A request was created; `becauseOfPolicy` when the server refused a direct download and
    /// Colophon asked instead.
    case requested(ShelfmarkRequest, becauseOfPolicy: Bool)

    var message: String {
        switch self {
        case .queued:
            return "Queued on Shelfmark. Colophon will tell you when it reaches your library."
        case .requested(_, let policy):
            return policy
                ? "Your Shelfmark account needs approval to download, so Colophon sent a request instead. An admin will review it."
                : "Requested. An admin will review it; you can follow it under Requests."
        }
    }
}

/// Downloads or requests, whichever the policy allows.
@MainActor
enum ShelfmarkAcquirer {
    static func acquire(release: ShelfmarkRelease?, book: ShelfmarkBook, note: String?, center: ShelfmarkCenter) async throws -> ShelfmarkAcquisition {
        guard let client = center.client else { throw ShelfmarkError.unauthorized }
        let action: ShelfmarkCapabilities.Action = release.map { center.capabilities?.action(for: $0) ?? .download } ?? .requestBook
        switch action {
        case .download:
            guard let release else { throw ShelfmarkError.unauthorized }
            do {
                let queued = try await client.queue(release, for: book)
                center.downloads.watch(taskID: queued.taskID, book: book, release: release)
                return .queued(taskID: queued.taskID)
            } catch ShelfmarkError.policy(let refusal) {
                // The policy changed since we looked: ask instead, the way the server wants.
                let asRelease = refusal.requiredMode == .requestRelease
                return try await request(client: client, center: center, book: book, release: asRelease ? release : nil,
                                         note: note, becauseOfPolicy: true)
            }
        case .requestRelease:
            return try await request(client: client, center: center, book: book, release: release, note: note, becauseOfPolicy: false)
        case .requestBook:
            return try await request(client: client, center: center, book: book, release: nil, note: note, becauseOfPolicy: false)
        case .unavailable:
            throw ShelfmarkError.policy(ShelfmarkServerError(status: 403, message: "Shelfmark's policy does not allow this for your account."))
        }
    }

    private static func request(client: ShelfmarkClient, center: ShelfmarkCenter, book: ShelfmarkBook, release: ShelfmarkRelease?,
                                note: String?, becauseOfPolicy: Bool) async throws -> ShelfmarkAcquisition {
        switch try await client.createRequest(book: book, release: release, note: note) {
        case .requested(let record):
            return .requested(record, becauseOfPolicy: becauseOfPolicy)
        case .queued(let queued):
            // The server's policy allowed a download after all and queued it.
            if let release { center.downloads.watch(taskID: queued.taskID, book: book, release: release) }
            return .queued(taskID: queued.taskID)
        }
    }
}

/// A metadata book: details, whether the library has it, and the way to get it.
struct ShelfmarkBookScreen: View {
    @State var book: ShelfmarkBook
    let libraryBookID: Int?
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var requesting = false
    @State private var outcome: String?

    var body: some View {
        let center = app.shelfmark!
        let caps = center.capabilities
        List {
            Section {
                // Cover above the text at accessibility sizes, beside it otherwise.
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                layout {
                    ShelfmarkCover(url: book.coverURL, title: book.title, authors: book.authorLine)
                        .frame(width: 110, height: 165)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.title).font(.title3.bold())
                            .accessibilityIdentifier("shelfmark.book.title")
                        if let subtitle = book.subtitle { Text(subtitle).font(.subheadline) }
                        Text(book.authorLine).foregroundStyle(.secondary)
                        if let year = book.publishYear { Text(String(year)).font(.caption).foregroundStyle(.secondary) }
                        if let series = book.seriesName {
                            Text(book.seriesPosition.map { "\(series) #\($0.formatted())" } ?? series)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.clear)
            }
            if let libraryBookID {
                Section {
                    NavigationLink {
                        BookDetailScreen(bookID: libraryBookID)
                    } label: {
                        Label("In your library", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    .accessibilityIdentifier("shelfmark.book.openLibraryBook")
                } footer: {
                    Text("Colophon matched this book to one in your library by ISBN or by title and author.")
                }
            } else if book.library?.ownsEbook == true {
                Section {
                    Label("Shelfmark says your library has this book", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
            }
            Section {
                if let outcome {
                    Label(outcome, systemImage: "checkmark.circle")
                        .accessibilityIdentifier("shelfmark.book.outcome")
                }
                if caps?.canSearchReleases() == true {
                    NavigationLink {
                        ShelfmarkReleasesScreen(book: book, purpose: .acquire)
                    } label: {
                        Label("Find Releases", systemImage: "list.bullet.rectangle")
                    }
                    .accessibilityIdentifier("shelfmark.book.findReleases")
                }
                // Once requested, a second request would only be refused as a duplicate.
                if caps?.canRequestBook() == true, outcome == nil {
                    Button("Request This Book", systemImage: "tray.and.arrow.up") { requesting = true }
                        .accessibilityIdentifier("shelfmark.book.request")
                }
                if caps?.canSearchReleases() != true, caps?.canRequestBook() != true {
                    Text(caps?.enabledSources().isEmpty == true
                         ? "No release source is enabled on this Shelfmark server, so there is nothing to download from."
                         : "Shelfmark's policy does not let this account download or request books.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("shelfmark.book.unavailable")
                }
            } header: {
                Text("Get This Book")
            }
            if !book.displayFields.isEmpty || book.publisher != nil || !book.isbns.isEmpty {
                Section("Details") {
                    ForEach(book.displayFields, id: \.self) { field in
                        LabeledContent(field.label, value: field.value)
                    }
                    if let publisher = book.publisher { LabeledContent("Publisher", value: publisher) }
                    ForEach(book.isbns, id: \.self) { LabeledContent("ISBN", value: $0) }
                    if let provider = book.providerDisplayName { LabeledContent("Source", value: provider) }
                }
            }
            if let description = book.description {
                Section("Description") {
                    Text(description).font(.callout)
                }
            }
        }
        .navigationTitle(book.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $requesting) {
            ShelfmarkConfirmSheet(book: book, release: nil, action: .requestBook) { result in
                outcome = result.message
            }
            .presentationDetents([.medium, .large])
        }
        .task {
            // Fill in what the search result left out (description, publisher).
            guard book.description == nil, let client = center.client,
                  let detail = try? await client.book(provider: book.provider, id: book.providerID) else { return }
            var merged = detail
            merged.library = merged.library ?? book.library
            book = merged
        }
    }
}

/// Confirms a download or request: what, from where, how big.
struct ShelfmarkConfirmSheet: View {
    let book: ShelfmarkBook
    let release: ShelfmarkRelease?
    let action: ShelfmarkCapabilities.Action
    /// Admin approval of a request: fulfil it with this release instead of acquiring.
    var fulfilRequestID: Int?
    let onDone: (ShelfmarkAcquisition) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var working = false
    @State private var error: String?

    private var actionTitle: String {
        if fulfilRequestID != nil { return "Approve with This Release" }
        switch action {
        case .download: return "Download"
        case .requestRelease: return "Request This Release"
        case .requestBook, .unavailable: return "Request Book"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Book") {
                    Text(book.title).font(.headline)
                    if !book.authorLine.isEmpty { Text(book.authorLine).foregroundStyle(.secondary) }
                }
                if let release {
                    Section("Release") {
                        Text(release.title).font(.subheadline)
                        LabeledContent("Source", value: ShelfmarkReleaseRow.sourceName(release))
                        if let format = release.format { LabeledContent("Format", value: format.uppercased()) }
                        if let size = release.size { LabeledContent("Size", value: size) }
                        if let language = release.language { LabeledContent("Language", value: ShelfmarkReleaseRow.languageName(language)) }
                    }
                }
                if fulfilRequestID == nil, action != .download, app.shelfmark.capabilities?.policy?.allowNotes != false {
                    Section {
                        TextField("Note for the admin (optional)", text: $note, axis: .vertical)
                            .accessibilityIdentifier("shelfmark.confirm.note")
                    } footer: {
                        Text("Your Shelfmark account needs an admin's approval, so this sends a request.")
                    }
                } else if action == .download, fulfilRequestID == nil {
                    Section {
                        EmptyView()
                    } footer: {
                        Text("Shelfmark downloads it and passes it to your library. Only download books you are entitled to.")
                    }
                }
                if let error {
                    Section {
                        Label(error, systemImage: "xmark.octagon").foregroundStyle(.red)
                            .accessibilityIdentifier("shelfmark.confirm.error")
                    }
                }
            }
            .navigationTitle(fulfilRequestID != nil ? "Approve Request" : action == .download ? "Download?" : "Request?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button(actionTitle) { Task { await confirm() } }
                            .accessibilityIdentifier("shelfmark.confirm.go")
                    }
                }
            }
        }
    }

    private func confirm() async {
        working = true
        defer { working = false }
        do {
            if let requestID = fulfilRequestID, let release {
                guard let client = app.shelfmark.client else { return }
                let record = try await client.fulfilRequest(id: requestID, with: .release(release))
                onDone(.requested(record, becauseOfPolicy: false))
            } else {
                let result = try await ShelfmarkAcquirer.acquire(release: release, book: book, note: note.isEmpty ? nil : note,
                                                                 center: app.shelfmark)
                onDone(result)
            }
            dismiss()
        } catch {
            self.error = ShelfmarkCenter.message(for: error)
        }
    }
}
#endif
