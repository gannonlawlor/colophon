import CWAClient
import SwiftUI

/// The account- and server-dependent features, each with why it may be missing (release plan
/// item 1.20). Wherever one of these is hidden, the app shows the reason from here, through
/// `FeatureUnavailableNote` or Settings → Account → What You Can Do (`AccountFeaturesView`).
///
/// Temporary conditions (offline, a server version editing is not turned on for) are not in
/// here: they disable controls with `AppModel.writeBlockReason` shown next to them.
enum AccountFeature: String, CaseIterable, Identifiable, Sendable {
    case download, edit, fetchMetadata, upload, publicShelves, koboShelves, admin

    var id: String { rawValue }

    var title: String {
        switch self {
        case .download: "Read and download books"
        case .edit: "Edit book details"
        case .fetchMetadata: "Fetch Metadata"
        case .upload: "Upload books and formats"
        case .publicShelves: "Change shared shelves"
        case .koboShelves: "Choose shelves for Kobo"
        case .admin: "Server Administration"
        }
    }

    /// The short name used in a sentence ("Edit and Add Format aren't available").
    var shortTitle: String {
        switch self {
        case .download: "Download"
        case .edit: "Edit"
        case .fetchMetadata: "Fetch Metadata"
        case .upload: "Upload"
        case .publicShelves: "Shared shelves"
        case .koboShelves: "Kobo shelves"
        case .admin: "Server Administration"
        }
    }

    var systemImage: String {
        switch self {
        case .download: "arrow.down.circle"
        case .edit: "pencil"
        case .fetchMetadata: "sparkle.magnifyingglass"
        case .upload: "arrow.up.doc"
        case .publicShelves: "square.stack"
        case .koboShelves: "books.vertical"
        case .admin: "server.rack"
        }
    }
}

/// Whether a feature is there for this account on this server, and in plain words why not.
enum FeatureAvailability: Equatable, Sendable {
    case available
    /// Not known yet (not signed in long enough to read the permissions, or not probed). The app
    /// then shows the feature and lets the server judge.
    case unknown
    case unavailable(String)

    var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }

    /// Where the administrator changes account permissions in Calibre-Web-Automated.
    static let permissionPlace = "the server’s administrator can turn it on for your account in Calibre-Web-Automated (Admin → Users)"

    /// - Parameters:
    ///   - permissions: what the account may do (`nil` before it was read).
    ///   - capabilities: what the server offers (unknown fields keep the feature).
    ///   - shelfOptions: the shelf form's options (`nil` before the form was read).
    static func of(_ feature: AccountFeature, permissions: AccountPermissions?, capabilities: ServerCapabilities,
                   shelfOptions: ShelfFormOptions?) -> FeatureAvailability {
        switch feature {
        case .download:
            guard let permissions, let canDownload = permissions.canDownload else { return .unknown }
            return canDownload ? .available
                : .unavailable("Reading and downloading books needs the Download permission; \(permissionPlace).")
        case .edit:
            // The same test as `AppModel.mayEditBooks`.
            if permissions?.canEdit == false {
                return .unavailable("Editing needs the Edit permission; \(permissionPlace).")
            }
            if capabilities.singleFieldEdits == false {
                return .unavailable("This server doesn’t offer the editing pages Colophon uses, so editing is off.")
            }
            return permissions == nil ? .unknown : .available
        case .fetchMetadata:
            if case .unavailable = of(.edit, permissions: permissions, capabilities: capabilities, shelfOptions: shelfOptions) {
                return .unavailable("Fetch Metadata changes book details, so it needs editing too.")
            }
            if capabilities.metadataProviders == false {
                return .unavailable("This server has no metadata source Colophon can search. The administrator can set one up in Calibre-Web-Automated (Admin → Metadata Providers).")
            }
            return permissions == nil ? .unknown : .available
        case .upload:
            // The layout's upload control, which CWA shows only with the role and uploads turned on.
            guard let permissions else { return .unknown }
            return permissions.canUpload ? .available
                : .unavailable("Uploading needs the Upload permission on your account and uploads turned on in the server’s settings (Admin → Basic Configuration → Feature Configuration). Ask the server’s administrator.")
        case .publicShelves:
            guard let shelfOptions else { return .unknown }
            return shelfOptions.canEditPublicShelves ? .available
                : .unavailable("Your own shelves are always yours to change. Shelves shared with everyone need the Edit Public Shelves permission; \(permissionPlace).")
        case .koboShelves:
            guard let shelfOptions else { return .unknown }
            if shelfOptions.offersKoboSync { return .available }
            return .unavailable(capabilities.koboSync == false
                ? "Kobo sync is off on this server. The administrator can turn it on in Calibre-Web-Automated (Admin → Basic Configuration → Feature Configuration)."
                : "Kobo sync is off on this server, or your account syncs all books rather than chosen shelves (Kobo sync settings in your profile on the server).")
        case .admin:
            guard let permissions else { return .unknown }
            if !permissions.isAdmin {
                return .unavailable("Server Administration (library refresh, server tasks, duplicates) is for admin accounts.")
            }
            if capabilities.cwaAdminRoutes == false {
                return .unavailable("This server doesn’t offer Calibre-Web-Automated’s admin pages Colophon uses.")
            }
            return .available
        }
    }

    /// One sentence naming several unavailable features ("Edit and Upload aren’t available to this account.").
    static func summary(_ features: [AccountFeature]) -> String? {
        guard !features.isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: features.map(\.shortTitle))
        return features.count == 1 ? "\(names) isn’t available to this account." : "\(names) aren’t available to this account."
    }
}

extension AppModel {
    /// Why `feature` is not there for the signed-in account (`nil` when it is, or not known yet).
    func unavailableReason(_ feature: AccountFeature) -> String? {
        availability(feature).reason
    }

    func availability(_ feature: AccountFeature) -> FeatureAvailability {
        FeatureAvailability.of(feature, permissions: serverInfo?.permissions, capabilities: capabilities, shelfOptions: shelfOptions)
    }
}

/// A footnote saying which of `features` this account lacks, with a "Why?" that opens the full
/// explanation. Shows nothing when all are available (or not known yet).
struct FeatureUnavailableNote: View {
    @Environment(AppModel.self) private var app
    let features: [AccountFeature]
    var identifier = "feature.unavailable"
    @State private var explaining = false

    /// The features to name: those with a reason, without Fetch Metadata when Edit is named (it
    /// follows from it).
    nonisolated static func missing(_ features: [AccountFeature], reason: (AccountFeature) -> String?) -> [AccountFeature] {
        let missing = features.filter { reason($0) != nil }
        return missing.contains(.edit) ? missing.filter { $0 != .fetchMetadata } : missing
    }

    var body: some View {
        let missing = Self.missing(features, reason: app.unavailableReason)
        if let summary = FeatureAvailability.summary(missing) {
            Button {
                explaining = true
            } label: {
                Label {
                    Text(summary) + Text(" Why?").foregroundStyle(.tint)
                } icon: {
                    Image(systemName: "lock")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(summary)
            .accessibilityHint("Explains why")
            .accessibilityIdentifier(identifier)
            .sheet(isPresented: $explaining) {
                NavigationStack {
                    AccountFeaturesView(highlighted: missing)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { explaining = false }
                                    .accessibilityIdentifier("features.done")
                            }
                        }
                }
            }
        }
    }
}

/// Settings → Account → What You Can Do: every account-dependent feature, on or off, with why.
struct AccountFeaturesView: View {
    @Environment(AppModel.self) private var app
    /// Features to list first (the ones a note asked about).
    var highlighted: [AccountFeature] = []

    private var ordered: [AccountFeature] {
        highlighted + AccountFeature.allCases.filter { !highlighted.contains($0) }
    }

    var body: some View {
        List {
            Section {
                ForEach(ordered) { feature in
                    FeatureAvailabilityRow(feature: feature, availability: app.availability(feature))
                }
            } footer: {
                Text("Permissions belong to your account on the server; the server’s administrator sets them in Calibre-Web-Automated. Colophon reads them when you sign in, and again with each sync.")
            }
            if let reason = app.writeBlockReason {
                Section {
                    Label(reason, systemImage: app.writeBlockSymbol)
                        .font(.footnote)
                } header: {
                    Text("Right now")
                }
            }
        }
        .navigationTitle("What You Can Do")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("features.list")
        .task { await app.loadShelfOptions() }
    }
}

struct FeatureAvailabilityRow: View {
    let feature: AccountFeature
    let availability: FeatureAvailability

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .imageScale(.large)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("features.\(feature.rawValue)")
    }

    private var symbol: String {
        switch availability {
        case .available: "checkmark.circle.fill"
        case .unknown: "questionmark.circle"
        case .unavailable: "lock.circle.fill"
        }
    }

    private var tint: Color {
        switch availability {
        case .available: .green
        case .unknown: .secondary
        case .unavailable: .orange
        }
    }

    private var detail: String {
        switch availability {
        case .available: "Available"
        case .unknown: "Not known yet: Colophon finds out after the next sync."
        case .unavailable(let reason): reason
        }
    }
}
