import SwiftUI

/// Settings → Kobo Sync: position sync, sync timing, Kobo token, and Kobo edition (KEPUB).
struct KoboSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var enteringToken = false
    @State private var tokenText = ""
    @State private var tokenRejected = false
    @State private var checking = false

    var body: some View {
        let reading = app.reading
        Form {
            Section {
                Toggle(isOn: Binding(get: { reading.syncsWithKobo }, set: { reading.syncsWithKobo = $0 })) {
                    Label("Sync Position with Kobo", systemImage: "arrow.triangle.2.circlepath")
                }
                .accessibilityIdentifier("settings.reading.koboSync")
                if reading.syncsWithKobo {
                    Picker("Update Position", selection: Binding(
                        get: { reading.positionSyncMode },
                        set: { reading.positionSyncMode = $0 }
                    )) {
                        ForEach(ReadingCenter.PositionSyncMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("settings.reading.syncMode")
                    LabeledContent("Kobo Sync") {
                        HStack(spacing: 6) {
                            if checking { ProgressView().controlSize(.small) }
                            Text(ReadingSettingsSection.describe(reading.koboLink))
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
            } header: {
                Text("Position Sync")
            } footer: {
                Text(reading.syncsWithKobo
                     ? "\(ReadingSettingsSection.syncFooter)\n\n\(reading.positionSyncMode.footer)"
                     : ReadingSettingsSection.syncFooter)
            }
            Section {
                Toggle(isOn: Binding(get: { reading.prefersKEPUB }, set: { reading.prefersKEPUB = $0 })) {
                    Label("Download Kobo Edition", systemImage: "book.closed")
                }
                .accessibilityIdentifier("settings.reading.preferKEPUB")
            } header: {
                Text("Kobo Edition")
            } footer: {
                Text(ReadingSettingsSection.kepubFooter)
            }
        }
        .navigationTitle("Kobo Sync")
        .navigationBarTitleDisplayMode(.inline)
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

    static func summary(for reading: ReadingCenter) -> String {
        guard reading.syncsWithKobo else { return "Off" }
        switch reading.koboLink {
        case .linked:
            return reading.positionSyncMode == .whileReading ? "Linked" : "Linked · \(reading.positionSyncMode.shortTitle)"
        case .unknown:
            return reading.positionSyncMode == .whileReading ? "On" : reading.positionSyncMode.shortTitle
        case .off:
            return "Off"
        case .serverDisabled:
            return "Off on server"
        case .invalidToken:
            return "Token refused"
        case .failed:
            return "Error"
        }
    }
}

/// Settings → Offline & Storage: downloaded books stored on this device.
struct DownloadedBooksSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmRemoveAll = false

    var body: some View {
        let reading = app.reading
        Section {
            LabeledContent("Downloaded", value: ReadingSettingsSection.downloadedSummary(
                count: reading.overview.downloaded.count,
                bytes: reading.downloadedSize
            ))
            .accessibilityIdentifier("settings.reading.downloaded")
            if !reading.overview.downloaded.isEmpty {
                Button("Remove All Downloads", role: .destructive) { confirmRemoveAll = true }
                    .accessibilityIdentifier("settings.reading.removeAll")
                    .confirmationDialog("Remove all downloaded books from this device?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
                        Button("Remove All Downloads", role: .destructive) { reading.removeAllDownloads() }
                    } message: {
                        Text("Reading positions are kept. Books are downloaded again when you read them.")
                    }
            }
        } header: {
            Text("Downloaded Books")
        } footer: {
            Text("Removing downloads keeps your positions. Books are downloaded again when you read them.")
        }
    }
}

/// Shared copy and formatting helpers for Kobo Sync and downloaded-book settings.
enum ReadingSettingsSection {
    static let syncFooter = """
        Sync Position with Kobo stores your reading position for each book you open on your server, \
        in its Kobo sync data, so you can pick up on your Kobo or here.
        """

    static let kepubFooter = """
        Download Kobo Edition is off unless you turn it on. When on, the server converts a book to \
        KEPUB the first time you read it here and adds that format to the book in your library, as \
        it does when a Kobo downloads the book. In return, your position matches your Kobo's to the \
        sentence; otherwise only the percentage is shared.
        """

    static let footer = "\(syncFooter)\n\n\(kepubFooter)\n\nRemoving downloads keeps your positions."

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
