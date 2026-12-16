import CWAClient
import LibraryStore
import LibrarySync
import SwiftUI

/// Value-based destinations pushed from the Settings root form so every link inside Settings
/// shares `TabStack`'s `NavigationPath` (never mixing inline closure links with path links).
enum SettingsRoute: Hashable {
    case addresses
    case serverAndEditing
    case metadataProviders
    case recentSends
    case kobo
    case offlineStorage
    case appIcon
    case privacy
    case diagnostics
    case about
}

/// Account, server, library tools, preferences, diagnostics, and sign-out.
struct SettingsView: View {
    /// False inside the iPad sidebar, whose detail column provides the stack.
    var embedsStack = true

    var body: some View {
        if embedsStack {
            TabStack(tab: .settings) { SettingsScreen() }
        } else {
            SettingsScreen()
                .browseDestinations()
                .pendingBook()
        }
    }
}

/// Dedicated child view inside `TabStack` so Settings' state and observable updates only
/// re-evaluate this screen, never `TabStack` or `NavigationStack(path:)`.
private struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var confirmSignOut = false
    @State private var lastFullSync: Date?
    @State private var headerHidden = false

    var body: some View {
        Form {
            Section("Account") {
                if let account = app.session?.account {
                    NavigationLink(value: SettingsRoute.addresses) {
                        ActiveAddressRow(account: account)
                    }
                    .accessibilityIdentifier("settings.addresses")
                    LabeledContent("User", value: account.username)
                    NavigationLink(value: SettingsRoute.serverAndEditing) {
                        LabeledContent {
                            Text(ServerAndEditingSettingsView.summary(
                                serverInfo: app.serverInfo,
                                writeAccess: account.writeAccess
                            ))
                        } label: {
                            Label("Server & Editing", systemImage: "checkmark.seal")
                        }
                    }
                    .accessibilityIdentifier("settings.serverAndEditing")
                }
            }
            Section("Library") {
                NavigationLink(value: BrowseRoute.attention) {
                    Label("Needs Attention", systemImage: "wand.and.stars")
                }
                .accessibilityIdentifier("settings.needsAttention")
                NavigationLink(value: SettingsRoute.metadataProviders) {
                    Label("Metadata Providers", systemImage: "list.number")
                }
                .accessibilityIdentifier("settings.metadataProviders")
                NavigationLink(value: SettingsRoute.recentSends) {
                    Label("Recent Sends", systemImage: "paperplane")
                }
                .accessibilityIdentifier("settings.recentSends")
                NavigationLink(value: BrowseRoute.uploads) {
                    Label("Uploads", systemImage: "arrow.up.doc")
                }
                .accessibilityIdentifier("settings.uploads")
                NavigationLink(value: BrowseRoute.wishlist) {
                    Label("Wishlist", systemImage: "star")
                }
                .accessibilityIdentifier("settings.wishlist")
            }
            if app.showsAdmin, app.session != nil {
                Section {
                    NavigationLink(value: BrowseRoute.admin) {
                        Label("Server Administration", systemImage: "server.rack")
                    }
                    .accessibilityIdentifier("settings.admin")
                } footer: {
                    Text("Library refresh, server tasks, background jobs and duplicates. Shown to admin accounts only.")
                }
            }
            Section("Preferences") {
                NavigationLink(value: SettingsRoute.kobo) {
                    LabeledContent {
                        Text(KoboSettingsView.summary(for: app.reading))
                    } label: {
                        Label("Kobo Sync", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .accessibilityIdentifier("settings.kobo")
                NavigationLink(value: SettingsRoute.offlineStorage) {
                    LabeledContent {
                        Text(OfflineStorageSettingsView.summary(covers: app.offlineCovers, reading: app.reading))
                    } label: {
                        Label("Offline & Storage", systemImage: "internaldrive")
                    }
                }
                .accessibilityIdentifier("settings.offlineStorage")
                AppIconNavigationRow(usesSettingsRoute: true)
                NavigationLink(value: SettingsRoute.privacy) {
                    LabeledContent {
                        Text(app.providerImages.loadsAutomatically ? "Previews On" : "Previews Off")
                    } label: {
                        Label("Privacy", systemImage: "hand.raised")
                    }
                }
                .accessibilityIdentifier("settings.privacy")
            }
            Section {
                LabeledContent("Status", value: SyncStatusText.describe(app.syncActivity, detailsPause: app.detailsPause))
                    .accessibilityIdentifier("settings.syncStatus")
                if let lastFullSync {
                    LabeledContent("Last full sync", value: lastFullSync.formatted(date: .abbreviated, time: .shortened))
                }
                Button("Sync Now") { app.refresh() }
                    .disabled(app.isSyncing)
            } header: {
                Text("Sync")
            } footer: {
                SyncStatusLine()
            }
            Section("App") {
                NavigationLink(value: SettingsRoute.diagnostics) {
                    LabeledContent {
                        if app.diagnosticReports.count > 0 {
                            Text(DiagnosticsText.reportCount(app.diagnosticReports.count))
                        }
                    } label: {
                        Label("Diagnostics", systemImage: "stethoscope")
                    }
                }
                .accessibilityIdentifier("settings.diagnostics")
                NavigationLink(value: SettingsRoute.about) {
                    LabeledContent {
                        Text(AppVersion.current)
                    } label: {
                        Label("About", systemImage: "info.circle")
                    }
                }
                .accessibilityIdentifier("settings.about")
            }
            Section {
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
                    .accessibilityIdentifier("settings.signOut")
            } footer: {
                Text("Signing out removes the password from this device and deletes the local copy of the library.")
            }
        }
        .trackRootTabHeaderScroll(isHidden: $headerHidden, enabled: app.navigator.usesTabs)
        .serverStatusBanner()
        .rootTabHeaderStyle(title: "Settings", isHidden: headerHidden, enabled: app.navigator.usesTabs)
        .navigationDestination(for: SettingsRoute.self) { route in
            switch route {
            case .addresses: AddressesSettingsView()
            case .serverAndEditing: ServerAndEditingSettingsView()
            case .metadataProviders: MetadataProvidersSettingsScreen()
            case .recentSends: RecentSendsScreen()
            case .kobo: KoboSettingsView()
            case .offlineStorage: OfflineStorageSettingsView()
            case .appIcon: AppIconPickerView()
            case .privacy: PrivacySettingsView()
            case .diagnostics: DiagnosticsSettingsView()
            case .about: AboutSettingsView()
            }
        }
        .confirmationDialog("Sign out and delete the local library?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { Task { await app.signOut() } }
        }
        .task(id: app.syncActivity) {
            let nextSync = try? app.store.syncDate(SyncStateKey.lastFullSync)
            if lastFullSync != nextSync { lastFullSync = nextSync }
        }
        .task {
            await app.offlineCovers.refreshUsageInBackground()
            app.diagnosticReports.refresh()
        }
    }
}
