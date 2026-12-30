import CWAClient
import LibrarySync
import SwiftUI

/// Settings → Server & Editing: server version, permissions, editing compatibility/toggle, and
/// probed server features.
struct ServerAndEditingSettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            if let info = app.serverInfo {
                Section("Server") {
                    LabeledContent("Version", value: info.version.displayName)
                    NavigationLink {
                        AccountFeaturesView()
                    } label: {
                        LabeledContent("Permissions", value: info.permissions.roleNames.joined(separator: ", ").ifEmpty("read only"))
                    }
                    .accessibilityIdentifier("settings.features")
                }
            }
            EditingAccessSection()
        }
        .navigationTitle("Server & Editing")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func summary(serverInfo: ServerInfo?, writeAccess: WriteAccessGrant?) -> String {
        guard let info = serverInfo else { return "" }
        switch WriteAccessPolicy.decide(version: info.version, grant: writeAccess, compatibility: info.version.appCompatibility) {
        case .allowed where info.version.appCompatibility == .tested:
            return info.version.displayName
        case .allowed:
            return "Editing On"
        default:
            return "Read Only"
        }
    }
}

/// Settings → Server & Editing: whether this server version may be edited, the switch that turns editing
/// on for an untested version (after the write self-check), and what the server offers.
struct EditingAccessSection: View {
    @Environment(AppModel.self) private var app
    @State private var checking = false
    @State private var confirmOff = false

    var body: some View {
        if app.session != nil {
            Section {
                if let info = app.serverInfo {
                    let grant = app.session?.account.writeAccess
                    switch WriteAccessPolicy.decide(version: info.version, grant: grant, compatibility: info.version.appCompatibility) {
                    case .allowed where info.version.appCompatibility == .tested:
                        Label("Tested with Colophon", systemImage: "checkmark.seal")
                    case .allowed:
                        Label("Editing is on for \(info.version.displayName)", systemImage: "pencil.circle")
                            .accessibilityIdentifier("settings.editingOn")
                        // Presentations hang on the buttons: attached to the Section inside the
                        // Settings list, SwiftUI never presented them.
                        Button("Turn Off Editing", role: .destructive) { confirmOff = true }
                            .accessibilityIdentifier("settings.turnOffEditing")
                            .confirmationDialog("Turn off editing for this server?", isPresented: $confirmOff, titleVisibility: .visible) {
                                Button("Turn Off Editing", role: .destructive) { app.turnOffEditing() }
                            } message: {
                                Text("You can turn it on again later; Colophon will run the check again first.")
                            }
                    case let decision:
                        Label(WriteAccessPolicy.reason(for: decision) ?? "", systemImage: "lock")
                            .accessibilityIdentifier("settings.editingOff")
                        if case .needsGrant = decision {
                            Button("Turn On Editing…") { checking = true }
                                .disabled(app.reachability.writeBlockReason != nil)
                                .accessibilityIdentifier("settings.turnOnEditing")
                                .sheet(isPresented: $checking) {
                                    WriteSelfCheckSheet()
                                }
                        }
                    }
                }
                NavigationLink {
                    ServerFeaturesView()
                } label: {
                    Label("Server Features", systemImage: "list.bullet.rectangle")
                }
                .accessibilityIdentifier("settings.serverFeatures")
            } header: {
                Text("Editing")
            } footer: {
                if app.isUntestedServer {
                    Text("Colophon was tested with \(ServerSupport.testedVersions). On another version, changes stay off until you turn editing on. Colophon first makes one small change to a book and undoes it, to check that changes arrive and can be verified. \(ServerSupport.grantScope(app.serverInfo?.version))")
                        .accessibilityIdentifier("settings.editingExplanation")
                }
            }
        }
    }
}

/// Explains the write self-check, runs it on request, and shows the outcome.
struct WriteSelfCheckSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var plan: WriteSelfCheck.Plan?
    @State private var loaded = false
    @State private var running = false
    @State private var outcome: WriteSelfCheck.Outcome?

    var body: some View {
        NavigationStack {
            Form {
                if let outcome {
                    Section {
                        switch outcome {
                        case .passed:
                            Label("The check passed. Editing is on for this server version.", systemImage: "checkmark.circle")
                        case .failed(let message):
                            Label(message, systemImage: "xmark.circle")
                            Text("Editing stays off.").foregroundStyle(.secondary)
                        case .notRestored(let message):
                            Label(message, systemImage: "exclamationmark.triangle")
                            Text("Editing stays off. Check the book in CWA’s web page.").foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("selfCheck.result")
                } else if let plan {
                    Section("What the check does") {
                        Text(plan.explanation)
                            .accessibilityIdentifier("selfCheck.explanation")
                    }
                    Section {
                        Button {
                            run(plan)
                        } label: {
                            if running {
                                HStack { ProgressView(); Text("Checking…") }
                            } else {
                                Text("Run the Check and Turn On Editing")
                            }
                        }
                        .disabled(running || app.reachability.writeBlockReason != nil)
                        .accessibilityIdentifier("selfCheck.run")
                    }
                } else if loaded {
                    Text("There is no book in the library to check with. Sync first, or add a book in CWA.")
                }
            }
            .navigationTitle("Turn On Editing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(outcome == nil ? "Cancel" : "Done") { dismiss() }
                        .disabled(running)
                }
            }
            .interactiveDismissDisabled(running)
            .task {
                plan = app.writeSelfCheckPlan()
                loaded = true
            }
        }
    }

    private func run(_ plan: WriteSelfCheck.Plan) {
        running = true
        Task {
            outcome = await app.turnOnEditing(plan)
            running = false
        }
    }
}

/// What the capability probe found on this server.
struct ServerFeaturesView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let capabilities = app.capabilities
        Form {
            Section {
                row("Editing single fields", capabilities.singleFieldEdits)
                // CWA 5 has other ways to do these two, so their old routes say nothing there.
                if capabilities.version?.usesJSONAPI != true {
                    row("Read and archive toggles", capabilities.toggleRoutes)
                    row("Book details (/ajax/book)", capabilities.bookDetailsRoute)
                }
                row("OPDS catalogue", capabilities.opdsFeeds)
                row("Magic Shelves", capabilities.magicShelves)
                row("Kobo sync", capabilities.koboSync)
                row("Metadata providers", capabilities.metadataProviders)
                row("Uploads (your account)", capabilities.uploads)
                if capabilities.formatUploads == false { row("Adding formats to a book", false) }
                if app.serverInfo?.permissions.isAdmin == true {
                    row("CWA administration", capabilities.cwaAdminRoutes)
                }
            } footer: {
                if let version = capabilities.version {
                    Text("Checked on \(version.displayName), \(capabilities.probedAt.formatted(date: .abbreviated, time: .shortened)). Colophon checks again when the server’s version changes. Only reading requests are used.")
                } else {
                    Text("Not checked yet. Colophon checks after the first sync, using only reading requests.")
                }
            }
        }
        .navigationTitle("Server Features")
    }

    private func row(_ title: String, _ value: Bool?) -> some View {
        LabeledContent(title, value: value.map { $0 ? "Available" : "Not offered" } ?? "Not checked")
    }
}
