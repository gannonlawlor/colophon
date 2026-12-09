import CWAClient
import SwiftUI

/// Server URL, credentials and optional custom headers; validates before continuing.
struct ConnectionView: View {
    @Environment(AppModel.self) private var app
    @State private var model = ConnectionViewModel()

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                if let message = app.startupMessage {
                    Section { Label(message, systemImage: "exclamationmark.triangle") }
                }
                Section {
                    TextField("https://books.example.ts.net", text: $model.serverURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("connection.serverURL")
                    TextField("Username", text: $model.username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("connection.username")
                    SecureField("Password", text: $model.password)
                        .textContentType(.password)
                        .accessibilityIdentifier("connection.password")
                } header: {
                    Text("Calibre-Web-Automated server")
                } footer: {
                    Text("Your password is stored in the Keychain and used to sign in again when the server ends the session.")
                }

                Section {
                    ForEach($model.headers) { $row in
                        VStack(alignment: .leading) {
                            TextField("Header name", text: $row.name)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("Value", text: $row.value)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                    .onDelete(perform: model.removeHeaders)
                    Button("Add Header", systemImage: "plus", action: model.addHeader)
                } header: {
                    Text("Custom headers")
                } footer: {
                    Text("Only needed when a proxy or gateway in front of the server expects extra headers. They are sent with every request.")
                }

                Section {
                    statusContent
                }
            }
            .navigationTitle("Connect")
            .onChange(of: model.serverURL) { model.didEdit() }
            .onChange(of: model.username) { model.didEdit() }
            .onChange(of: model.password) { model.didEdit() }
            .onChange(of: model.headers) { model.didEdit() }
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
        Button("Connect") {
            Task { await model.validate(using: app) }
        }
        .disabled(!model.canSubmit)
        .accessibilityIdentifier("connection.connect")
    }
}

/// Server version and permissions after a successful validation.
private struct ValidatedSummary: View {
    let result: ConnectionViewModel.Validated

    var body: some View {
        LabeledContent("Server", value: "CWA \(result.info.version.description)")
            .accessibilityIdentifier("connection.version")
        if result.info.version.compatibility == .untested {
            Label("This version has not been tested with Colophon (tested: \(ServerVersion.tested.description)).",
                  systemImage: "exclamationmark.triangle")
                .font(.footnote)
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
