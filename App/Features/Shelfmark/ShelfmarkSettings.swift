#if SHELFMARK
import CWAClient
import SwiftUI

/// Settings → Shelfmark: connect, or show the connection with what the account may do.
struct ShelfmarkSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmRemove = false

    var body: some View {
        let center = app.shelfmark!
        Section {
            if let connection = center.connection {
                LabeledContent("Server", value: connection.serverURL)
                    .accessibilityIdentifier("settings.shelfmark.server")
                switch center.state {
                case .connecting where center.info == nil:
                    HStack { ProgressView(); Text("Connecting…").foregroundStyle(.secondary) }
                case .unavailable(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.shelfmark.error")
                    Button("Try Again") { Task { await center.refresh() } }
                default:
                    EmptyView()
                }
                if let info = center.info {
                    ShelfmarkAccountSummary(info: info, usesLibrarySignIn: connection.method == .libraryAccount)
                }
                NavigationLink {
                    ShelfmarkHomeView()
                } label: {
                    Label("Find Book", systemImage: "magnifyingglass")
                }
                .accessibilityIdentifier("settings.shelfmark.open")
                Toggle("Show Find Book Tab", isOn: Binding(
                    get: { center.preferences.showsFindBookTab },
                    set: {
                        // A Find Book visit from Settings would otherwise move to the new tab.
                        if app.navigator.destination == .shelfmark { app.navigator.open(.settings) }
                        center.preferences.showsFindBookTab = $0
                    }
                ))
                .accessibilityIdentifier("settings.shelfmark.findBookTab")
                NavigationLink {
                    ShelfmarkFormatOrderScreen()
                } label: {
                    LabeledContent("Preferred Formats", value: center.preferences.formatOrder.prefix(3).map { $0.uppercased() }.joined(separator: ", "))
                }
                .accessibilityIdentifier("settings.shelfmark.formats")
                Picker("Wait for Import", selection: Binding(
                    get: { center.handoff.giveUpMinutes },
                    set: { center.handoff.giveUpMinutes = $0 }
                )) {
                    ForEach(ShelfmarkImportSchedule.giveUpChoices, id: \.self) { minutes in
                        Text(minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h").tag(minutes)
                    }
                }
                .accessibilityIdentifier("settings.shelfmark.importWait")
                NavigationLink {
                    ShelfmarkConnectionScreen(existing: connection)
                } label: {
                    Label("Edit Connection", systemImage: "pencil")
                }
                .accessibilityIdentifier("settings.shelfmark.edit")
                Button("Remove Shelfmark", role: .destructive) { confirmRemove = true }
                    .accessibilityIdentifier("settings.shelfmark.remove")
            } else {
                NavigationLink {
                    ShelfmarkConnectionScreen(existing: nil)
                } label: {
                    Label("Connect to Shelfmark", systemImage: "link")
                }
                .accessibilityIdentifier("settings.shelfmark.connect")
            }
        } header: {
            Text("Shelfmark")
        } footer: {
            Text(center.isConfigured
                 ? "Search for books and send them to your library through your Shelfmark server. The Find Book tab puts that search in the tab bar; without it, Find Book stays here. Wait for Import is how long Colophon looks for a downloaded book in your library before it stops checking. Only obtain books you are entitled to; you are responsible for what you download."
                 : "Optional. Connect your own Shelfmark server to search for books and send them to your library. Only obtain books you are entitled to; you are responsible for what you download.")
        }
        .confirmationDialog("Remove the Shelfmark connection?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await app.removeShelfmark() } }
                .accessibilityIdentifier("settings.shelfmark.confirmRemove")
        } message: {
            Text("Colophon forgets the server and its credentials. Nothing on the Shelfmark server changes.")
        }
    }
}

/// Version, who you are and what you may do.
struct ShelfmarkAccountSummary: View {
    let info: ShelfmarkAccountInfo
    var usesLibrarySignIn = false

    var body: some View {
        LabeledContent("Version", value: "Shelfmark \(info.version ?? "unknown")")
            .accessibilityIdentifier("shelfmark.version")
        if !info.isTestedVersion {
            Label("Colophon was tested with Shelfmark \(ShelfmarkAccountInfo.testedVersion).", systemImage: "exclamationmark.triangle")
                .font(.footnote)
        }
        if !info.config.isUniversalSearch {
            Label("This server uses direct search mode. Colophon's search needs universal mode.", systemImage: "exclamationmark.triangle")
                .font(.footnote)
        }
        LabeledContent("Signed in as", value: "\(info.who), \(info.role)")
            .accessibilityIdentifier("shelfmark.user")
        if usesLibrarySignIn {
            Label("With your library sign-in", systemImage: "person.badge.key")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("shelfmark.librarySignIn")
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("You can").font(.subheadline).foregroundStyle(.secondary)
            ForEach(info.abilities, id: \.self) { line in
                Label(line, systemImage: "checkmark")
                    .font(.subheadline)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shelfmark.abilities")
    }
}

/// Add or edit the connection. Validates before saving.
struct ShelfmarkConnectionScreen: View {
    let existing: StoredShelfmarkConnection?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var draft = StoredShelfmarkConnection(serverURL: "", method: .apiKey)
    @State private var headers: [HeaderRow] = []
    @State private var phase: Phase = .editing
    private enum Field: Hashable { case url, apiKey, username, password }
    @FocusState private var focus: Field?
    @State private var loaded = false
    /// The server's sign-in mode, learned from `/api/auth/check` once an address is typed.
    @State private var authMode: ShelfmarkAuthMode?
    /// The user picked a method themselves; advice no longer changes it.
    @State private var methodChosenByUser = false

    enum Phase {
        case editing
        case validating(ShelfmarkConnector.Step)
        case failed(String)
        case validated(ShelfmarkClient, ShelfmarkAccountInfo)
    }

    private var isBusy: Bool { if case .validating = phase { return true } else { return false } }

    private var canSubmit: Bool {
        guard !draft.serverURL.trimmingCharacters(in: .whitespaces).isEmpty, !isBusy else { return false }
        switch draft.method {
        case .apiKey: return !draft.apiKey.trimmingCharacters(in: .whitespaces).isEmpty
        case .password: return !draft.username.trimmingCharacters(in: .whitespaces).isEmpty && !draft.password.isEmpty
        case .libraryAccount: return libraryUsername != nil
        }
    }

    /// The library account's username when it has a password Shelfmark could reuse.
    private var libraryUsername: String? { app.shelfmark.libraryCredentials()?.username }

    private var advice: ShelfmarkSignInAdvice {
        ShelfmarkSignInAdvice.make(authMode: authMode, libraryUsername: libraryUsername)
    }

    /// The advice's methods, plus the current one (an existing connection keeps its method).
    private var methods: [StoredShelfmarkConnection.Method] {
        var methods = advice.offeredMethods
        if !methods.contains(draft.method) { methods.append(draft.method) }
        return methods
    }

    var body: some View {
        Form {
            Section {
                TextField("https://shelfmark.example.com", text: $draft.serverURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .url)
                    .submitLabel(.done)
                    .onSubmit { focus = nil }
                    .accessibilityIdentifier("shelfmark.connection.url")
                Picker("Sign in with", selection: Binding(get: { draft.method }, set: {
                    draft.method = $0
                    methodChosenByUser = true
                })) {
                    ForEach(methods) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("shelfmark.connection.method")
            } header: {
                Text("Shelfmark server")
            } footer: {
                if let note = advice.note {
                    Text(note).accessibilityIdentifier("shelfmark.connection.advice")
                }
            }

            Section {
                switch draft.method {
                case .apiKey:
                    SecureField("API key", text: $draft.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .apiKey)
                        .onSubmit { focus = nil }
                    .accessibilityIdentifier("shelfmark.connection.apiKey")
                    Picker("Send as", selection: $draft.apiKeyHeader) {
                        Text("Authorization: Bearer").tag(ShelfmarkAuth.APIKeyHeader.bearer)
                        Text("X-Api-Key").tag(ShelfmarkAuth.APIKeyHeader.xApiKey)
                    }
                case .password:
                    TextField("Username", text: $draft.username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .username)
                    .accessibilityIdentifier("shelfmark.connection.username")
                    SecureField("Password", text: $draft.password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .onSubmit { focus = nil }
                    .accessibilityIdentifier("shelfmark.connection.password")
                case .libraryAccount:
                    if let libraryUsername {
                        LabeledContent("Account", value: libraryUsername)
                            .accessibilityIdentifier("shelfmark.connection.libraryAccount")
                    } else {
                        Label(ShelfmarkConnectionError.noLibraryPassword.errorDescription ?? "", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
            } footer: {
                switch draft.method {
                case .apiKey:
                    Text("The API key gives full admin access to this Shelfmark server. It needs an https:// address, and is stored in the Keychain.")
                        .accessibilityIdentifier("shelfmark.connection.keyWarning")
                case .password:
                    Text("For Shelfmark's built-in or Calibre-Web sign-in. The password is stored in the Keychain and used to sign in again when the session ends.")
                case .libraryAccount:
                    Text("Uses the username and password Colophon already keeps for your library; nothing is copied, and a new library password is picked up automatically. Shelfmark keeps its own session (no cookies are shared between the servers).")
                }
            }

            Section {
                ForEach($headers) { $row in
                    VStack(alignment: .leading) {
                        TextField("Header name", text: $row.name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Value", text: $row.value)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                .onDelete { headers.remove(atOffsets: $0) }
                Button("Add Header", systemImage: "plus") { headers.append(HeaderRow()) }
            } header: {
                Text("Custom headers")
            } footer: {
                Text("Only needed when a proxy in front of Shelfmark expects extra headers. They are sent with every request.")
            }

            Section {
                status
            }
        }
        .navigationTitle(existing == nil ? "Connect to Shelfmark" : "Shelfmark Connection")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let existing {
                draft = existing
                headers = existing.customHeaders.map { HeaderRow(name: $0.name, value: $0.value) }
            }
        }
        .onChange(of: draft) { if !isBusy { phase = .editing } }
        .onChange(of: headers) { if !isBusy { phase = .editing } }
        .task(id: draft.serverURL) { await detectAuthMode() }
    }

    /// Asks the typed address how it signs people in (debounced) and applies the advice.
    private func detectAuthMode() async {
        let url = draft.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { authMode = nil; return }
        do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
        let mode = await app.shelfmark.detectAuthMode(serverURL: url, headers: connection.customHeaders)
        guard !Task.isCancelled else { return }
        authMode = mode
        if existing == nil, !methodChosenByUser, let suggested = advice.suggestedMethod {
            draft.method = suggested
        }
    }

    @ViewBuilder private var status: some View {
        switch phase {
        case .editing:
            connectButton
        case .validating(let step):
            HStack { ProgressView(); Text(step.rawValue).foregroundStyle(.secondary) }
                .accessibilityIdentifier("shelfmark.connection.progress")
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon")
                .foregroundStyle(.red)
                .accessibilityIdentifier("shelfmark.connection.error")
            connectButton
        case .validated(let client, let info):
            ShelfmarkAccountSummary(info: info, usesLibrarySignIn: draft.method == .libraryAccount)
            Button("Save") { save(client: client, info: info) }
                .bold()
                .accessibilityIdentifier("shelfmark.connection.save")
        }
    }

    private var connectButton: some View {
        Button("Check Connection") { Task { await validate() } }
            .disabled(!canSubmit)
            .accessibilityIdentifier("shelfmark.connection.check")
    }

    private var connection: StoredShelfmarkConnection {
        var connection = draft
        connection.serverURL = connection.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        connection.apiKey = connection.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        connection.username = connection.username.trimmingCharacters(in: .whitespaces)
        connection.customHeaders = headers
            .filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { CustomHeader(name: $0.name.trimmingCharacters(in: .whitespaces), value: $0.value) }
        // Only the chosen method's secret is kept; the library method keeps none.
        switch connection.method {
        case .apiKey: connection.username = ""; connection.password = ""
        case .password: connection.apiKey = ""
        case .libraryAccount: connection.apiKey = ""; connection.username = ""; connection.password = ""
        }
        return connection
    }

    private func validate() async {
        // The keyboard would cover the result (and the tab bar after saving).
        focus = nil
        phase = .validating(.reaching)
        do {
            let client = try app.shelfmark.makeClient(for: connection)
            let info = try await ShelfmarkConnector.validate(client) { phase = .validating($0) }
            phase = .validated(client, info)
        } catch {
            phase = .failed(ShelfmarkCenter.message(for: error))
        }
    }

    private func save(client: ShelfmarkClient, info: ShelfmarkAccountInfo) {
        do {
            try app.shelfmark.save(connection, client: client, info: info)
            app.updateShelfmarkFinder()
            dismiss()
        } catch {
            phase = .failed("The connection could not be saved: \(error.localizedDescription)")
        }
    }
}

/// Preferred release formats, EPUB first; the order releases are sorted in.
struct ShelfmarkFormatOrderScreen: View {
    @Environment(AppModel.self) private var app
    @State private var order: [String] = []

    var body: some View {
        List {
            Section {
                Text("EPUB").foregroundStyle(.secondary)
                    .accessibilityLabel("EPUB, always first")
                ForEach(order.filter { $0 != "epub" }, id: \.self) { format in
                    Text(format.uppercased())
                }
                .onMove { source, destination in
                    var rest = order.filter { $0 != "epub" }
                    rest.move(fromOffsets: source, toOffset: destination)
                    order = ["epub"] + rest
                    app.shelfmark.preferences.setFormatOrder(order)
                }
            } footer: {
                Text("Releases are listed in this order (EPUB always first). Drag to reorder.")
            }
            Section {
                Button("Restore Default Order") {
                    app.shelfmark.preferences.reset()
                    order = app.shelfmark.preferences.formatOrder
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Preferred Formats")
        .onAppear { order = app.shelfmark.preferences.formatOrder }
    }
}
#endif
