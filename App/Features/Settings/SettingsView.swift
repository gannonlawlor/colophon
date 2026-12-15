import CWAClient
import LibraryStore
import LibrarySync
import SwiftUI

/// Account, server, library tools, preferences, diagnostics, and sign-out.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmSignOut = false
    @State private var lastFullSync: Date?
    @State private var headerHidden = false

    /// False inside the iPad sidebar, whose detail column provides the stack.
    var embedsStack = true

    /// Places the navigator can ask this tab to show (deep links, intents, other screens).
    private static var pushedPlaces: [AppNavigator.Destination] {
        [.attention, .wishlist, .uploads, .admin]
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
                        NavigationLink {
                            ServerAndEditingSettingsView()
                        } label: {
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
                }
                if app.showsAdmin, let admin = app.makeAdminModel() {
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
                Section("Preferences") {
                    NavigationLink {
                        KoboSettingsView()
                    } label: {
                        LabeledContent {
                            Text(KoboSettingsView.summary(for: app.reading))
                        } label: {
                            Label("Kobo Sync", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .accessibilityIdentifier("settings.kobo")
                    NavigationLink {
                        OfflineStorageSettingsView()
                    } label: {
                        LabeledContent {
                            Text(OfflineStorageSettingsView.summary(covers: app.offlineCovers, reading: app.reading))
                        } label: {
                            Label("Offline & Storage", systemImage: "internaldrive")
                        }
                    }
                    .accessibilityIdentifier("settings.offlineStorage")
                    AppIconNavigationRow()
                    NavigationLink {
                        PrivacySettingsView()
                    } label: {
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
                    NavigationLink {
                        DiagnosticsSettingsView()
                    } label: {
                        LabeledContent {
                            if app.diagnosticReports.count > 0 {
                                Text(DiagnosticsText.reportCount(app.diagnosticReports.count))
                            }
                        } label: {
                            Label("Diagnostics", systemImage: "stethoscope")
                        }
                    }
                    .accessibilityIdentifier("settings.diagnostics")
                    NavigationLink {
                        AboutSettingsView()
                    } label: {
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
            .navigationTitle("Settings")
            .toolbarTitleDisplayMode(app.navigator.usesTabs ? .inlineLarge : .automatic)
            .rootTabHeaderVisibility(isHidden: headerHidden, enabled: app.navigator.usesTabs)
            .browseDestinations()
            .pendingBook(.settings)
            .pushesPlaces(Self.pushedPlaces)
            .confirmationDialog("Sign out and delete the local library?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) { Task { await app.signOut() } }
            }
            .task(id: app.syncActivity) {
                lastFullSync = try? app.store.syncDate(SyncStateKey.lastFullSync)
            }
            .onAppear {
                app.offlineCovers.refreshUsage()
                app.diagnosticReports.refresh()
            }
        }
        .inNavigationStack(embedsStack)
    }
}
