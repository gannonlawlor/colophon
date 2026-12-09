import AVFoundation
import CWAClient
import LibraryStore
import SwiftUI
import VisionKit

/// Scan or type an ISBN, then see whether the library has it, look it up and add it to the
/// wishlist. Presented as a sheet from the Wishlist.
struct ISBNScanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var model: ISBNLookupModel

    var body: some View {
        NavigationStack {
            Group {
                if model.isbn == nil {
                    ISBNEntryView(model: model)
                } else {
                    ISBNResultView(model: model)
                }
            }
            .navigationTitle(model.isbn == nil ? "Scan ISBN" : "ISBN \(model.isbn?.display ?? "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("scan.done")
                }
                if model.isbn != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Scan Another", systemImage: "barcode.viewfinder") { model.reset() }
                            .accessibilityIdentifier("scan.again")
                    }
                }
            }
            .browseDestinations()
        }
        .onDisappear { model.cancelLookup() }
    }
}

/// The camera (when the device has one and allows it) and manual entry.
private struct ISBNEntryView: View {
    @Bindable var model: ISBNLookupModel
    @FocusState private var fieldFocused: Bool
    @State private var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)

    private var scannerAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    var body: some View {
        Form {
            Section {
                if scannerAvailable {
                    BarcodeScanner { payload in model.scanned(payload) }
                        .frame(height: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .listRowInsets(EdgeInsets())
                        .accessibilityLabel("Camera viewfinder. Point it at the barcode on the back of a book.")
                } else {
                    unavailableNote
                }
                if let simulated = AppConfiguration.simulatedScan {
                    Button("Simulate Scan", systemImage: "barcode") { model.scanned(simulated) }
                        .accessibilityIdentifier("scan.simulate")
                }
            } footer: {
                if scannerAvailable {
                    Text("Point the camera at the barcode on the back cover (EAN-13, starting 978 or 979).")
                }
            }

            Section {
                TextField("ISBN-10 or ISBN-13", text: $model.entry)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($fieldFocused)
                    .submitLabel(.search)
                    .onSubmit { model.submitEntry() }
                    .accessibilityIdentifier("scan.manualField")
                Button("Look Up") { model.submitEntry() }
                    .disabled(model.entry.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("scan.lookUp")
            } header: {
                Text("Type the ISBN")
            } footer: {
                if let problem = model.entryProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("scan.problem")
                }
            }
        }
        .onAppear {
            if cameraAccess == .notDetermined, DataScannerViewController.isSupported {
                Task {
                    _ = await AVCaptureDevice.requestAccess(for: .video)
                    cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
                }
            }
        }
    }

    @ViewBuilder private var unavailableNote: some View {
        if !DataScannerViewController.isSupported {
            Label("This device cannot scan barcodes. Type the ISBN below.", systemImage: "camera.badge.ellipsis")
                .foregroundStyle(.secondary)
        } else if cameraAccess == .denied || cameraAccess == .restricted {
            VStack(alignment: .leading, spacing: 8) {
                Label("Colophon is not allowed to use the camera.", systemImage: "video.slash")
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Allow in Settings", destination: url)
                }
            }
        } else {
            Label("The camera is not available right now. Type the ISBN below.", systemImage: "camera")
                .foregroundStyle(.secondary)
        }
    }
}

/// VisionKit's live scanner limited to EAN-13; reports each new barcode payload.
private struct BarcodeScanner: UIViewControllerRepresentable {
    let onBarcode: @MainActor (String) -> Bool

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onBarcode = onBarcode
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onBarcode: onBarcode) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onBarcode: @MainActor (String) -> Bool
        private var lastPayload: String?

        init(onBarcode: @escaping @MainActor (String) -> Bool) {
            self.onBarcode = onBarcode
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let barcode) = item, let payload = barcode.payloadStringValue, payload != lastPayload else { continue }
                lastPayload = payload
                if onBarcode(payload) {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    dataScanner.stopScanning()
                    return
                }
            }
        }
    }
}

/// The library match, the lookup, and Add to Wishlist.
struct ISBNResultView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: ISBNLookupModel
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            if !model.libraryBooks.isEmpty {
                Section {
                    ForEach(model.libraryBooks) { book in
                        NavigationLink(value: BrowseRoute.book(book.id)) {
                            LibraryBookRow(book: book)
                        }
                    }
                } header: {
                    Label("In Your Library", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("scan.inLibrary")
                } footer: {
                    if model.candidates.isEmpty && !model.isSearching {
                        Button("Look Up Anyway") { model.lookUp() }
                            .accessibilityIdentifier("scan.lookUpAnyway")
                    }
                }
            }

            if let existing = model.existing {
                Section {
                    Label(existing.isAcquired ? "On your wishlist, and now in your library" : "Already on your wishlist",
                          systemImage: "star.fill")
                        .accessibilityIdentifier("scan.onWishlist")
                    Text("Added \(existing.addedAt.formatted(date: .abbreviated, time: .omitted))")
                        .foregroundStyle(.secondary)
                }
            }

            if model.isSearching {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Looking up the ISBN with the server’s metadata providers…")
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("scan.searching")
                    Button("Stop", role: .cancel) { model.cancelLookup() }
                }
            } else if let error = model.lookupError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .accessibilityIdentifier("scan.lookupError")
                    Button("Try Again") { model.lookUp() }
                } footer: {
                    Text("You can still add the book by typing its title.")
                }
            } else if model.candidates.isEmpty, model.libraryBooks.isEmpty, model.existing == nil, model.isbn != nil {
                Section {
                    Text("No provider knows this ISBN. Type the title to add it anyway.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("scan.noResults")
                }
            }

            if let selected = model.selected {
                Section("Found") {
                    ProviderRecordCard(record: selected)
                    if model.candidates.count > 1 {
                        DisclosureGroup("Other Matches (\(model.candidates.count - 1))") {
                            ForEach(model.candidates.filter { $0.id != selected.id }.prefix(8)) { record in
                                Button { model.choose(record) } label: {
                                    ProviderRecordCard(record: record, compact: true)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            if !model.possibleMatches.isEmpty {
                Section {
                    ForEach(model.possibleMatches) { book in
                        NavigationLink(value: BrowseRoute.book(book.id)) {
                            LibraryBookRow(book: book)
                        }
                    }
                } header: {
                    Label("Possibly In Your Library", systemImage: "questionmark.circle")
                        .accessibilityIdentifier("scan.possibleMatch")
                } footer: {
                    Text("Same title and author, different or unknown ISBN (another edition?).")
                }
            }

            if model.existing == nil && (model.libraryBooks.isEmpty || !model.candidates.isEmpty) {
                wishlistSection
            }

            // Looking elsewhere only makes sense for a book the library does not have.
            if model.libraryBooks.isEmpty {
                WishlistExtensionActions(isbn: model.isbn, title: model.title, authors: model.authors, onFind: { dismiss() })
            }
        }
    }

    @ViewBuilder private var wishlistSection: some View {
        Section {
            TextField("Title", text: $model.title)
                .accessibilityIdentifier("scan.title")
            TextField("Author", text: $model.authors)
                .accessibilityIdentifier("scan.authors")
            TextField("Note (optional)", text: $model.note, axis: .vertical)
                .accessibilityIdentifier("scan.note")
            if let added = model.added {
                Label(added.item.isAcquired ? "Added. It is already in your library." : "Added to your wishlist",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityIdentifier("scan.added")
            } else {
                Button("Add to Wishlist", systemImage: "star") { model.addToWishlist() }
                    .disabled(!model.canAdd)
                    .accessibilityIdentifier("scan.addToWishlist")
            }
            if let error = model.addError {
                Text(error).foregroundStyle(.red)
            }
        } header: {
            Text("Wishlist")
        } footer: {
            Text("The wishlist stays on this device. When the book appears in your library, Colophon marks it acquired.")
        }
    }
}

/// A library book in a result list.
private struct LibraryBookRow: View {
    let book: BookListItem

    var body: some View {
        HStack(spacing: 12) {
            BookCoverView(book: book, width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).font(.headline)
                Text(book.authors).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// A provider's answer: cover, title, authors, publisher and year, and which provider.
struct ProviderRecordCard: View {
    let record: ProviderRecord
    var compact = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RemoteCover(url: record.coverURL, title: record.title, authors: record.authors.joined(separator: " & "),
                        width: compact ? 36 : 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.title)
                    .font(compact ? .subheadline.weight(.semibold) : .headline)
                    .accessibilityIdentifier("scan.resultTitle")
                if !record.authors.isEmpty {
                    Text(record.authors.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                }
                let details = [record.publisher, ISBNLookupModel.year(record.publishedDate).map(String.init)].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                Text(record.providerName).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A cover from a provider's public URL, or the generated placeholder.
struct RemoteCover: View {
    let url: String?
    let title: String
    let authors: String
    let width: CGFloat

    var body: some View {
        Group {
            if let url, let link = URL(string: url), link.scheme == "https" {
                AsyncImage(url: link) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        CoverPlaceholder(title: title, authors: authors)
                    }
                }
            } else {
                CoverPlaceholder(title: title, authors: authors)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}
