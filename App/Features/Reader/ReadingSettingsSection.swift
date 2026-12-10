import SwiftUI

/// Settings → Reading: Kobo position sync, which edition to download, and downloaded books.
struct ReadingSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmRemoveAll = false
    @State private var enteringToken = false
    @State private var tokenText = ""
    @State private var tokenRejected = false
    @State private var checking = false

    var body: some View {
        let reading = app.reading
        Section {
            Toggle(isOn: Binding(get: { reading.syncsWithKobo }, set: { reading.syncsWithKobo = $0 })) {
                Label("Sync Position with Kobo", systemImage: "arrow.triangle.2.circlepath")
            }
            .accessibilityIdentifier("settings.reading.koboSync")
            if reading.syncsWithKobo {
                LabeledContent("Kobo Sync") {
                    HStack(spacing: 6) {
                        if checking { ProgressView().controlSize(.small) }
                        Text(Self.describe(reading.koboLink))
                    }
                }
                .accessibilityIdentifier("settings.reading.koboStatus")
                if reading.koboLink != .linked {
                    Button("Check Again") {
                        checking = true
                        Task {
                            _ = await reading.token()
                            checking = false
                        }
                    }
                    .disabled(checking)
                    .accessibilityIdentifier("settings.reading.checkKobo")
                }
                Button(reading.koboToken == nil ? "Enter Kobo Token…" : "Change Kobo Token…") {
                    tokenText = ""
                    tokenRejected = false
                    enteringToken = true
                }
                .accessibilityIdentifier("settings.reading.enterToken")
            }
            Toggle(isOn: Binding(get: { reading.prefersKEPUB }, set: { reading.prefersKEPUB = $0 })) {
                Label("Download Kobo Edition", systemImage: "book.closed")
            }
            .accessibilityIdentifier("settings.reading.preferKEPUB")
            LabeledContent("Downloaded", value: Self.downloadedSummary(count: reading.overview.downloaded.count, bytes: reading.downloadedSize))
                .accessibilityIdentifier("settings.reading.downloaded")
            if !reading.overview.downloaded.isEmpty {
                Button("Remove All Downloads", role: .destructive) { confirmRemoveAll = true }
                    .accessibilityIdentifier("settings.reading.removeAll")
            }
        } header: {
            Text("Reading")
        } footer: {
            Text(Self.footer)
        }
        .confirmationDialog("Remove all downloaded books from this device?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { reading.removeAllDownloads() }
        } message: {
            Text("Reading positions are kept. Books are downloaded again when you read them.")
        }
        .alert("Kobo Token", isPresented: $enteringToken) {
            TextField("Token or api_endpoint line", text: $tokenText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save") {
                if !reading.setToken(tokenText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    tokenRejected = true
                }
            }
            if reading.koboToken != nil {
                Button("Read from Server", role: .destructive) { reading.setToken(nil) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Colophon reads the token from the server's Kobo Sync page on its own. Paste one only if that fails: the token, or the api_endpoint line from the Kobo's configuration.")
        }
        .alert("That isn’t a Kobo token", isPresented: $tokenRejected) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Paste the token itself (a long run of letters and numbers) or the whole api_endpoint line: …/kobo/<token>.")
        }
    }

    static let footer = """
        Sync Position with Kobo stores your reading position for each book you open on your server, \
        in its Kobo sync data, so you can pick up on your Kobo or here.

        Download Kobo Edition is off unless you turn it on. When on, the server converts a book to \
        KEPUB the first time you read it here and adds that format to the book in your library, as \
        it does when a Kobo downloads the book. In return, your position matches your Kobo's to the \
        sentence; otherwise only the percentage is shared.

        Removing downloads keeps your positions.
        """

    static func describe(_ link: ReadingCenter.KoboLink) -> String {
        switch link {
        case .unknown: "Not checked yet"
        case .linked: "Linked"
        case .off: "Off"
        case .serverDisabled: "Off on the server"
        case .invalidToken: "Token refused"
        case .failed(let message): message
        }
    }

    static func downloadedSummary(count: Int, bytes: Int64) -> String {
        guard count > 0 else { return "None" }
        let books = count == 1 ? "1 book" : "\(count) books"
        return "\(books) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
    }
}
