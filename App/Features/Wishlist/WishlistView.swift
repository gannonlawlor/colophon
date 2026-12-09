import LibraryStore
import SwiftUI

/// The Wishlist: books the user wants, scanned or typed. Local to this device.
struct WishlistView: View {
    /// False inside the iPad sidebar, whose detail column provides the stack.
    var embedsStack = true

    var body: some View {
        Group {
            WishlistList()
                .browseDestinations()
                .pendingBook(.wishlist)
                #if SHELFMARK
                .pushesPlaces([.shelfmark])
                #endif
        }
        .inNavigationStack(embedsStack)
    }
}

/// The list itself, also used as the iPad sidebar destination.
struct WishlistList: View {
    @Environment(AppModel.self) private var app
    @State private var items = LiveQuery<[WishlistItem]>([])
    @State private var all = LiveQuery<[WishlistItem]>([])
    @State private var search = ""
    @State private var scanModel: ISBNLookupModel?
    @State private var pendingDelete: WishlistItem?

    var body: some View {
        #if SHELFMARK
        // Read here, in the body, so the toolbar follows the connection being added or removed.
        let showsShelfmark = app.shelfmark?.isConfigured == true
        #endif
        List {
            let wanted = items.value.filter { !$0.isAcquired }
            let acquired = items.value.filter(\.isAcquired)
            if !wanted.isEmpty {
                Section("Wanted") {
                    ForEach(wanted) { row($0) }
                }
            }
            if !acquired.isEmpty {
                Section {
                    ForEach(acquired) { row($0) }
                } header: {
                    Text("In Your Library")
                } footer: {
                    Text("Books from your wishlist that have since appeared in the library.")
                }
            }
        }
        .accessibilityIdentifier("wishlist.list")
        .overlay {
            if items.hasReceived && items.value.isEmpty {
                if search.isEmpty {
                    ContentUnavailableView {
                        Label("No Books on Your Wishlist", systemImage: "star")
                    } description: {
                        Text("Scan the barcode on a book, or type its ISBN, to remember it here.")
                    } actions: {
                        Button("Scan ISBN") { startScan() }
                            .buttonStyle(.borderedProminent)
                    }
                    .accessibilityIdentifier("wishlist.empty")
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .navigationTitle("Wishlist")
        .searchable(text: $search, prompt: "Title, author, ISBN, note")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Scan ISBN", systemImage: "barcode.viewfinder") { startScan() }
                    .accessibilityIdentifier("wishlist.scan")
                    .keyboardShortcut("b", modifiers: [.command, .shift])
            }
            #if SHELFMARK
            if showsShelfmark {
                ToolbarItem(placement: .primaryAction) {
                    Button("Shelfmark", systemImage: "magnifyingglass.circle") { app.shelfmark.openSearch(nil) }
                        .accessibilityIdentifier("wishlist.shelfmark")
                }
            }
            #endif
            ToolbarItem(placement: .secondaryAction) {
                ShareLink(item: WishlistItem.shareText(all.value)) {
                    Label("Share Wishlist", systemImage: "square.and.arrow.up")
                }
                .disabled(all.value.isEmpty)
                .accessibilityIdentifier("wishlist.share")
            }
        }
        .sheet(item: $scanModel) { model in
            ISBNScanSheet(model: model)
                .presentationSizing(.form)
        }
        .confirmationDialog("Remove from your wishlist?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingDelete) { item in
            Button("Remove “\(item.title)”", role: .destructive) { delete([item]) }
                .accessibilityIdentifier("wishlist.confirmDelete")
        }
        .task(id: search) { await items.follow(app.store.observeWishlist(search: search)) }
        .task { await all.follow(app.store.observeWishlist()) }
    }

    private func row(_ item: WishlistItem) -> some View {
        NavigationLink {
            WishlistItemDetail(itemID: item.id)
        } label: {
            WishlistRow(item: item)
        }
        .swipeActions {
            Button("Remove", systemImage: "trash", role: .destructive) { delete([item]) }
        }
        .contextMenu {
            if let isbn = item.isbn {
                Button("Copy ISBN", systemImage: "doc.on.doc") { UIPasteboard.general.string = isbn.isbn13 }
            }
            ShareLink(item: WishlistItem.shareText([item])) { Label("Share", systemImage: "square.and.arrow.up") }
            ForEach(WishlistFinders.shared.finders, id: \.id) { finder in
                Button(finder.title, systemImage: finder.systemImage) {
                    Task { await finder.find(WishlistQuery(isbn: item.isbn, title: item.title, authors: item.authors)) }
                }
            }
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive) { pendingDelete = item }
        }
    }

    private func startScan() {
        scanModel = app.makeISBNLookupModel()
    }

    private func delete(_ items: [WishlistItem]) {
        try? app.store.deleteWishlistItems(ids: items.map(\.id))
        pendingDelete = nil
    }
}

extension ISBNLookupModel: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}

struct WishlistRow: View {
    let item: WishlistItem

    var body: some View {
        HStack(spacing: 12) {
            RemoteCover(url: item.coverURL, title: item.title, authors: item.authors, width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.headline)
                if !item.authors.isEmpty {
                    Text(item.authors).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    if item.isAcquired {
                        // Not a Label: a list row pads a label's icon to the row-icon width.
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("In library")
                        }
                        .foregroundStyle(.green)
                        .accessibilityElement(children: .combine)
                    }
                    if let note = item.note {
                        Text(note).lineLimit(1)
                    } else if let isbn = item.isbn {
                        Text(isbn.isbn13).monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("wishlist.row")
    }
}

/// One wishlist item: details, note, open in library, share, remove.
struct WishlistItemDetail: View {
    let itemID: Int64
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var items = LiveQuery<[WishlistItem]>([])
    @State private var note = ""
    @State private var confirmDelete = false

    private var item: WishlistItem? { items.value.first { $0.id == itemID } }

    var body: some View {
        Form {
            if let item {
                Section {
                    HStack(alignment: .top, spacing: 16) {
                        RemoteCover(url: item.coverURL, title: item.title, authors: item.authors, width: 80)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.title3.weight(.semibold))
                            if !item.authors.isEmpty { Text(item.authors).foregroundStyle(.secondary) }
                            let details = [item.publisher, item.year.map(String.init)].compactMap { $0 }
                            if !details.isEmpty {
                                Text(details.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    if let isbn = item.isbn {
                        LabeledContent("ISBN-13", value: isbn.isbn13)
                            .textSelection(.enabled)
                        if let ten = isbn.isbn10 {
                            LabeledContent("ISBN-10", value: ten)
                                .textSelection(.enabled)
                        }
                    }
                    LabeledContent("Added", value: item.addedAt.formatted(date: .abbreviated, time: .omitted))
                }
                if item.isAcquired {
                    Section {
                        if let bookID = item.acquiredBookID {
                            NavigationLink(value: BrowseRoute.book(bookID)) {
                                Label("Open in Library", systemImage: "books.vertical")
                            }
                            .accessibilityIdentifier("wishlist.openBook")
                        }
                        if let acquired = item.acquiredAt {
                            LabeledContent("Appeared in library", value: acquired.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                }
                Section("Note") {
                    TextField("Edition, price, who recommended it…", text: $note, axis: .vertical)
                        .onSubmit { saveNote() }
                        .accessibilityIdentifier("wishlist.note")
                }
                WishlistExtensionActions(isbn: item.isbn, title: item.title, authors: item.authors)
                Section {
                    ShareLink(item: WishlistItem.shareText([item])) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    Button("Remove from Wishlist", systemImage: "trash", role: .destructive) { confirmDelete = true }
                        .accessibilityIdentifier("wishlist.delete")
                }
            }
        }
        .navigationTitle("Wishlist")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove from your wishlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                try? app.store.deleteWishlistItems(ids: [itemID])
                dismiss()
            }
            .accessibilityIdentifier("wishlist.confirmDelete")
        }
        .task { await items.follow(app.store.observeWishlist()) }
        .onChange(of: item?.note, initial: true) { _, stored in note = stored ?? "" }
        .onDisappear { saveNote() }
    }

    private func saveNote() {
        guard let item, (item.note ?? "") != note.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        try? app.store.updateWishlistNote(id: itemID, note: note)
    }
}
