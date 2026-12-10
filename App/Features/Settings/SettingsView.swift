import CWAClient
import LibraryStore
import LibrarySync
import SwiftUI

/// Account, server, sync status and sign-out.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmSignOut = false
    @State private var lastFullSync: Date?

    /// False inside the iPad sidebar, whose detail column provides the stack.
    var embedsStack = true

    /// Places the navigator can ask this tab to show (deep links, intents, other screens).
    private static var pushedPlaces: [AppNavigator.Destination] {
        #if SHELFMARK
        [.attention, .wishlist, .uploads, .admin, .shelfmark]
        #else
        [.attention, .wishlist, .uploads, .admin]
        #endif
    }

    var body: some View {
        Group {
            Form {
                Section("Account") {
                    if let account = app.session?.account {
                        NavigationLink {
                            AddressesSettingsView()
                        } label: {
                            ActiveAddressRow(account: account)
                        }
                        .accessibilityIdentifier("settings.addresses")
                        LabeledContent("User", value: account.username)
                    }
                    if let info = app.serverInfo {
                        LabeledContent("Version", value: "CWA \(info.version.description)")
                        LabeledContent("Permissions", value: info.permissions.roleNames.joined(separator: ", ").ifEmpty("read only"))
                    }
                }
                Section {
                    NavigationLink(value: BrowseRoute.attention) {
                        Label("Needs Attention", systemImage: "wand.and.stars")
                    }
                    .accessibilityIdentifier("settings.needsAttention")
                    NavigationLink {
                        MetadataProvidersSettingsScreen()
                    } label: {
                        Label("Metadata Providers", systemImage: "list.number")
                    }
                    .accessibilityIdentifier("settings.metadataProviders")
                    NavigationLink {
                        RecentSendsScreen()
                    } label: {
                        Label("Recent Sends", systemImage: "paperplane")
                    }
                    .accessibilityIdentifier("settings.recentSends")
                    NavigationLink {
                        UploadsScreen()
                    } label: {
                        Label("Uploads", systemImage: "arrow.up.doc")
                    }
                    .accessibilityIdentifier("settings.uploads")
                    NavigationLink {
                        WishlistList()
                    } label: {
                        Label("Wishlist", systemImage: "star")
                    }
                    .accessibilityIdentifier("settings.wishlist")
                } header: {
                    Text("Library")
                } footer: {
                    Text("Books missing a cover, description, tags and more (also in Recently Added), which providers Fetch Metadata asks and in which order, what you have sent to your devices, books you have uploaded, and books you want (scan an ISBN to remember one).")
                }
                if app.serverInfo?.permissions.isAdmin == true, let admin = app.makeAdminModel() {
                    Section {
                        NavigationLink {
                            AdminView(model: admin)
                        } label: {
                            Label("Server Administration", systemImage: "server.rack")
                        }
                        .accessibilityIdentifier("settings.admin")
                    } footer: {
                        Text("Library refresh, server tasks, background jobs and duplicates. Shown to admin accounts only.")
                    }
                }
                #if SHELFMARK
                // After Server Administration, so the admin row stays where admins (and the UI
                // tests) expect it, just below Library.
                ShelfmarkSettingsSection()
                #endif
                OfflineSettingsSection()
                AppIconSettingsSection()
                Section("Sync") {
                    LabeledContent("Status", value: SyncStatusText.describe(app.syncActivity))
                        .accessibilityIdentifier("settings.syncStatus")
                    if let lastFullSync {
                        LabeledContent("Last full sync", value: lastFullSync.formatted(date: .abbreviated, time: .shortened))
                    }
                    Button("Sync Now") { app.refresh() }
                        .disabled(app.isSyncing)
                }
                SessionDiagnosticsSection()
                Section {
                    Button("Sign Out", role: .destructive) { confirmSignOut = true }
                        .accessibilityIdentifier("settings.signOut")
                } footer: {
                    Text("Signing out removes the password from this device and deletes the local copy of the library.")
                }
            }
            .serverStatusBanner()
            .navigationTitle("Settings")
            .browseDestinations()
            .pendingBook(.settings)
            .pushesPlaces(Self.pushedPlaces)
            .confirmationDialog("Sign out and delete the local library?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) { Task { await app.signOut() } }
            }
            .task(id: app.syncActivity) {
                lastFullSync = try? app.store.syncDate(SyncStateKey.lastFullSync)
            }
        }
        .inNavigationStack(embedsStack)
    }
}
