import CWAClient
import SwiftUI
import UniformTypeIdentifiers
import UploadKit

/// Book file types offered in the document picker (the server decides what it accepts).
enum BookFileTypes {
    static let all: [UTType] = {
        var types: [UTType] = [.epub, .pdf, .plainText, .rtf]
        for ext in ["mobi", "azw3", "azw", "kepub", "fb2", "cbz", "cbr", "cb7", "docx", "odt", "djvu", "lit", "prc"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }()
}

/// Add Books: choose files to upload as new books, and the uploads so far (from the app and from
/// the share extension). Uploads continue in the background when this closes.
struct AddBooksSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        picking = true
                    } label: {
                        Label("Choose Files…", systemImage: "doc.badge.plus")
                    }
                    .accessibilityIdentifier("upload.choose")
                    if AppConfiguration.offersTestUploadBook {
                        Button {
                            let title = "Colophon UI Test Upload \(Int(Date().timeIntervalSince1970))"
                            app.uploads.add(data: MinimalEPUB.make(title: title, author: "Colophon Test"), fileName: "\(title).epub")
                        } label: {
                            Label("Upload a Generated Test Book", systemImage: "hammer")
                        }
                        .accessibilityIdentifier("upload.testBook")
                    }
                } footer: {
                    Text("The server reads each book’s title, authors and cover from the file. You can also share a book file to Colophon from Files, Mail or Safari. Uploads continue in the background.")
                }
                UploadsSection()
            }
            .navigationTitle("Add Books")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("upload.done")
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: BookFileTypes.all, allowsMultipleSelection: true) { result in
                if case .success(let urls) = result, !urls.isEmpty {
                    app.uploads.add(urls)
                }
            }
            .onAppear { app.uploads.reload() }
            .onDisappear { app.uploads.markSeen() }
        }
    }
}

/// Settings → Uploads.
struct UploadsScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            UploadsSection()
        }
        .navigationTitle("Uploads")
        .onAppear { app.uploads.reload() }
        .onDisappear { app.uploads.markSeen() }
    }
}

struct UploadsSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let center = app.uploads
        Section {
            if center.items.isEmpty {
                Text("No uploads yet.").foregroundStyle(.secondary)
                    .accessibilityIdentifier("upload.empty")
            }
            ForEach(center.items) { item in
                UploadRow(item: item, fraction: center.fractions[item.id])
                    .swipeActions {
                        if item.state.isFinished {
                            Button("Remove", role: .destructive) { center.remove(item) }
                        }
                    }
            }
        } header: {
            HStack {
                Text("Uploads")
                Spacer()
                if center.items.contains(where: { $0.state.isFinished }) {
                    Button("Clear Finished") { center.clearFinished() }
                        .font(.footnote)
                        .accessibilityIdentifier("upload.clearFinished")
                }
            }
        }
    }
}

private struct UploadRow: View {
    let item: UploadItem
    let fraction: Double?
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.fileName).lineLimit(2)
                Spacer()
                if item.byteCount > 0 {
                    Text(item.byteCount.formatted(.byteCount(style: .file)))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            let (text, image, color) = Self.describe(item)
            Label(text, systemImage: image)
                .font(.footnote)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
            if item.state == .uploading, let fraction {
                ProgressView(value: fraction)
            }
            HStack {
                Text(item.origin == .shareExtension ? "Shared to Colophon" : "Added in Colophon")
                Text(item.createdAt, format: .relative(presentation: .named))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if app.uploads.canRetry(item) {
                Button("Retry") { app.uploads.retry(item) }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("upload.retry")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("upload.row")
    }

    static func describe(_ item: UploadItem) -> (String, String, Color) {
        switch item.state {
        case .waiting: ("Waiting to upload (when the server can be reached)", "clock", .secondary)
        case .uploading: ("Uploading…", "arrow.up.circle", .secondary)
        case .accepted: ("Uploaded; the server is adding it to the library…", "hourglass", .secondary)
        case .inLibrary(_, let title): ("In your library as “\(title)”", "checkmark.circle", .green)
        case .formatAdded: ("Format added to the book", "checkmark.circle", .green)
        case .failed(let reason): ("Not uploaded: \(reason)", "exclamationmark.triangle", .orange)
        }
    }
}
