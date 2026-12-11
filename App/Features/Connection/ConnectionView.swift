import CWAClient
import SwiftUI

/// Server URL, credentials and optional custom headers; validates before continuing.
struct ConnectionView: View {
    @Environment(AppModel.self) private var app
    @State private var model = ConnectionViewModel()
    @State private var editingAlternate: AlternateTarget?
    @State private var browserConfiguration: BrowserTarget?
    @State private var showsAddressHelp = false

    private struct BrowserTarget: Identifiable {
        let configuration: ServerConfiguration
        var id: String { configuration.baseURL.absoluteString }
    }

    private enum AlternateTarget: Identifiable {
        case new
        case existing(ServerAddress)
        var id: String {
            switch self {
            case .new: "new"
            case .existing(let address): address.id.uuidString
            }
        }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                if let message = app.startupMessage {
                    Section { Label(message, systemImage: "exclamationmark.triangle") }
                }
                Section {
                    HStack {
                        TextField(ConnectionViewModel.addressPlaceholder, text: $model.serverURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("connection.serverURL")
                        Button {
                            showsAddressHelp = true
                        } label: {
                            Image(systemName: "questionmark.circle")
                                .imageScale(.large)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Which address?")
                        .accessibilityHint("Shows examples for a server at home, with a domain name, or through a VPN")
                        .accessibilityIdentifier("connection.addressHelp")
                    }
                    if let hint = AddressHint.hint(for: model.serverURL) {
                        Label(hint, systemImage: "lightbulb")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("connection.addressHint")
                    }
                    if ServerAddress.isPlainHTTPToAnotherMachine(model.serverURL) {
                        PlainHTTPToggle(accepted: $model.plainHTTPAccepted, url: model.serverURL)
                    }
                    Picker("Sign in with", selection: $model.method) {
                        ForEach(SignInMethod.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("connection.method")
                    if model.method == .password {
                        TextField("Username", text: $model.username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("connection.username")
                        SecureField("Password", text: $model.password)
                            .textContentType(.password)
                            .accessibilityIdentifier("connection.password")
                    }
                    Button {
                        Task { await model.testPrimary(using: app) }
                    } label: {
                        if model.isTesting {
                            HStack { ProgressView(); Text("Testing…").foregroundStyle(.secondary) }
                        } else {
                            Label("Test Address", systemImage: "stethoscope")
                        }
                    }
                    .disabled(model.serverURL.trimmingCharacters(in: .whitespaces).isEmpty || model.isTesting || model.isBusy)
                    .accessibilityIdentifier("connection.test")
                    if let report = model.report {
                        AddressTestReportView(report: report) { certificate in
                            Task { await model.trustCertificate(certificate, using: app) }
                        }
                        if let suggestion = report.suggestion, suggestion.method != model.method {
                            Button("Use \(suggestion.method.title)", systemImage: "arrow.right.circle") { model.acceptSuggestion() }
                                .accessibilityIdentifier("connection.useSuggestion")
                        }
                    }
                } header: {
                    Text("Calibre-Web-Automated server")
                } footer: {
                    Text(methodFooter)
                }

                HeaderRowsSection(headers: $model.headers,
                                  footer: model.method == .headers
                                      ? "The header the gateway in front of the server sets for a signed-in user (for CWA’s “Allow Reverse Proxy Authentication”), for example X-Remote-User with your account name. Sent with every request to this address."
                                      : "Only needed when a proxy or gateway in front of the server expects extra headers. They are sent with every request to this address.")

                Section {
                    ForEach(Array(model.alternates.enumerated()), id: \.element.id) { index, address in
                        Button {
                            editingAlternate = .existing(address)
                        } label: {
                            AddressRow(address: address, position: index + 1)
                        }
                        .tint(.primary)
                        .contextMenu {
                            Button("Use as Main Address", systemImage: "arrow.up.to.line") { model.makePrimary(address) }
                        }
                    }
                    .onMove { model.alternates.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { model.alternates.remove(atOffsets: $0) }
                    Button("Add Another Address", systemImage: "plus") { editingAlternate = .new }
                        .accessibilityIdentifier("connection.addAddress")
                } header: {
                    Text("Other addresses")
                } footer: {
                    Text("Optional: other ways to reach the same server, such as your home network address next to one that works away from home. Colophon uses the first address that answers, in this order, and checks a new address leads to the same library before using it.")
                }

                Section {
                    statusContent
                } footer: {
                    Text(ServerSupport.summary)
                        .accessibilityIdentifier("connection.support")
                }
            }
            .navigationTitle("Connect")
            .onChange(of: model.serverURL) { model.didEdit() }
            .onChange(of: model.username) { model.didEdit() }
            .onChange(of: model.password) { model.didEdit() }
            .onChange(of: model.method) { model.didEdit() }
            .onChange(of: model.plainHTTPAccepted) { model.didEdit() }
            .onChange(of: model.headers) { model.didEdit() }
            .onChange(of: model.alternates) { model.didEdit() }
            .sheet(isPresented: $showsAddressHelp) {
                AddressHelpSheet()
            }
            .sheet(item: $browserConfiguration) { target in
                BrowserSignInSheet(model: BrowserSignInModel(configuration: target.configuration, app: app)) { result in
                    Task { await model.validate(using: app, browser: result) }
                }
            }
            .sheet(item: $editingAlternate) { target in
                let credentials = model.username.isEmpty || model.password.isEmpty ? nil
                    : Credentials(username: model.username, password: model.password)
                switch target {
                case .new:
                    AddressEditorSheet(address: nil, title: "Another Address", credentials: credentials, method: model.method) { model.alternates.append($0) }
                case .existing(let address):
                    AddressEditorSheet(address: address, title: address.displayName, credentials: credentials, method: model.method) { edited in
                        model.alternates = model.alternates.map { $0.id == edited.id ? edited : $0 }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch model.state {
        case .editing:
            connectButton
        case .validating(let step):
            HStack {
                ProgressView()
                Text(step.rawValue).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("connection.progress")
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon")
                .foregroundStyle(.red)
                .accessibilityIdentifier("connection.error")
            connectButton
        case .validated(let result):
            ValidatedSummary(result: result)
            Button("Continue") { model.continueToLibrary(using: app) }
                .bold()
                .accessibilityIdentifier("connection.continue")
        }
    }

    private var connectButton: some View {
        Button(model.method == .browser ? "Sign In with Web Page…" : "Connect") {
            if model.method == .browser {
                if let configuration = model.primaryConfiguration {
                    browserConfiguration = BrowserTarget(configuration: configuration)
                } else {
                    Task { await model.validate(using: app) } // reports the invalid address
                }
            } else {
                Task { await model.validate(using: app) }
            }
        }
        .disabled(!model.canSubmit)
        .accessibilityIdentifier("connection.connect")
    }

    private var methodFooter: String {
        switch model.method {
        case .password:
            "Your password is stored in the Keychain and used to sign in again when the server ends the session. Test Address explains what is wrong when an address does not work, and suggests another way to sign in when the server needs one."
        case .browser:
            "Sign in on the server’s own page: its form, a GitHub or single sign-on button, or a gateway’s sign-in page in front of it. Colophon keeps the session (in the Keychain), never the password, and asks you to sign in again when the session ends. Google does not allow sign-in inside apps."
        case .headers:
            "For a gateway that signs users in itself and tells CWA who they are with a header. Nothing else is sent: no form, no password."
        }
    }
}

/// Server version and permissions after a successful validation.
private struct ValidatedSummary: View {
    let result: ConnectionViewModel.Validated

    var body: some View {
        LabeledContent("Server", value: "CWA \(result.info.version.description)")
            .accessibilityIdentifier("connection.version")
        if result.info.version.compatibility == .untested {
            Label(ServerSupport.untested(result.info.version), systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .accessibilityIdentifier("connection.untested")
        }
        LabeledContent("Books", value: "\(result.bookTotal)")
        LabeledContent("Permissions", value: result.info.permissions.roleNames.joined(separator: ", ").ifEmpty("read only"))
            .accessibilityIdentifier("connection.permissions")
    }
}

extension String {
    func ifEmpty(_ replacement: String) -> String {
        isEmpty ? replacement : self
    }
}
