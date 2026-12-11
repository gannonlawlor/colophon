import CWAClient
import Foundation
import Testing
@testable import Colophon

/// Item 1.20: the first-run introduction, the address hints and why a feature is missing.
@Suite("onboarding")
struct OnboardingTests {
    @Test func theIntroductionIsShownOnce() throws {
        let defaults = try #require(UserDefaults(suiteName: "colophon.tests.\(UUID().uuidString)"))
        #expect(!IntroductionState.hasBeenSeen(in: defaults))
        IntroductionState.markSeen(in: defaults)
        #expect(IntroductionState.hasBeenSeen(in: defaults))
    }

    @Test func theIntroductionNamesEachPermission() {
        #expect(IntroductionView.permissions.map(\.name) == ["Download", "Edit", "Upload", "Admin"])
    }

    // MARK: Address hints

    @Test func aHomeServerWithoutSchemeIsToldAboutHTTPAndThePort() {
        #expect(AddressHint.hint(for: "192.168.1.20") == "Servers on a home network usually need http:// and a port, for example http://192.168.1.20:8083.")
        #expect(AddressHint.hint(for: "nas.local:8090") == "Servers on a home network usually need http:// and a port, for example http://nas.local:8090.")
        #expect(AddressHint.hint(for: "books.lan")?.contains("http://books.lan:8083") == true)
    }

    @Test func anIPAddressWithoutPortIsToldThePort() {
        #expect(AddressHint.hint(for: "http://192.168.1.20")?.contains("http://192.168.1.20:8083") == true)
        #expect(AddressHint.hint(for: "http://192.168.1.20:8083") == nil)
    }

    @Test func aCopiedPageIsReducedToTheServersAddress() {
        #expect(AddressHint.hint(for: "https://books.example.com/login")?.contains("for example https://books.example.com.") == true)
        #expect(AddressHint.hint(for: "https://books.example.com/calibre/book/12")?.contains("https://books.example.com/calibre.") == true)
        #expect(AddressHint.hint(for: "http://192.168.1.20:8083/opds")?.contains("http://192.168.1.20:8083.") == true)
        #expect(AddressHint.hint(for: "https://books.example.com/books") == nil, "a path prefix, not a page")
        #expect(AddressHint.hint(for: "https://books.example.com/calibre") == nil)
    }

    @Test func noHintForWhatLooksRight() {
        for address in ["", "https://books.example.com", "books.example.com", "http://127.0.0.1:18083", "localhost:8083",
                        "http://books.tail1234.ts.net:8083", "not a url"] {
            #expect(AddressHint.hint(for: address) == nil, "\(address)")
        }
    }

    // MARK: Feature availability

    func permissions(admin: Bool = false, upload: Bool = false, edit: Bool = false, download: Bool? = true) -> AccountPermissions {
        AccountPermissions(isAdmin: admin, canUpload: upload, canEdit: edit, canDelete: nil, canDownload: download)
    }

    @Test func everyFeatureIsUnknownBeforeThePermissionsAreRead() {
        for feature in AccountFeature.allCases {
            #expect(FeatureAvailability.of(feature, permissions: nil, capabilities: .unknown, shelfOptions: nil) == .unknown, "\(feature)")
        }
    }

    @Test func aMissingPermissionIsNamedWithWhereToGetIt() {
        let reader = permissions()
        let edit = FeatureAvailability.of(.edit, permissions: reader, capabilities: .unknown, shelfOptions: nil)
        #expect(edit.reason?.contains("Edit permission") == true)
        #expect(edit.reason?.contains("Admin → Users") == true)
        #expect(FeatureAvailability.of(.upload, permissions: reader, capabilities: .unknown, shelfOptions: nil).reason?.contains("Upload permission") == true)
        #expect(FeatureAvailability.of(.admin, permissions: reader, capabilities: .unknown, shelfOptions: nil).reason?.contains("admin accounts") == true)
        #expect(FeatureAvailability.of(.fetchMetadata, permissions: reader, capabilities: .unknown, shelfOptions: nil).reason?.contains("needs editing") == true)
        #expect(FeatureAvailability.of(.download, permissions: permissions(download: false), capabilities: .unknown, shelfOptions: nil).reason?.contains("Download permission") == true)
        #expect(FeatureAvailability.of(.download, permissions: permissions(download: nil), capabilities: .unknown, shelfOptions: nil) == .unknown)
    }

    @Test func aMissingServerFeatureIsNamedAsTheServers() {
        let editor = permissions(admin: true, edit: true)
        var capabilities = ServerCapabilities(serverVersion: "CWA/v4.0.8", singleFieldEdits: false, cwaAdminRoutes: false, metadataProviders: false)
        #expect(FeatureAvailability.of(.edit, permissions: editor, capabilities: capabilities, shelfOptions: nil).reason?.contains("This server doesn’t offer") == true)
        #expect(FeatureAvailability.of(.admin, permissions: editor, capabilities: capabilities, shelfOptions: nil).reason?.contains("admin pages") == true)
        capabilities.singleFieldEdits = true
        #expect(FeatureAvailability.of(.edit, permissions: editor, capabilities: capabilities, shelfOptions: nil) == .available)
        #expect(FeatureAvailability.of(.fetchMetadata, permissions: editor, capabilities: capabilities, shelfOptions: nil).reason?.contains("Metadata Providers") == true)
    }

    @Test func shelfOptionsDecideSharedAndKoboShelves() {
        let options = ShelfFormOptions(canEditPublicShelves: false, offersKoboSync: false)
        #expect(FeatureAvailability.of(.publicShelves, permissions: nil, capabilities: .unknown, shelfOptions: options).reason?.contains("Edit Public Shelves") == true)
        var capabilities = ServerCapabilities.unknown
        capabilities.koboSync = false
        #expect(FeatureAvailability.of(.koboShelves, permissions: nil, capabilities: capabilities, shelfOptions: options).reason?.hasPrefix("Kobo sync is off on this server.") == true)
        #expect(FeatureAvailability.of(.koboShelves, permissions: nil, capabilities: .unknown,
                                       shelfOptions: ShelfFormOptions(canEditPublicShelves: true, offersKoboSync: true)) == .available)
    }

    @Test func theNoteNamesWhatIsMissingInOneSentence() {
        let reasons: [AccountFeature: String] = [.edit: "x", .fetchMetadata: "y", .upload: "z"]
        let missing = FeatureUnavailableNote.missing([.download, .edit, .fetchMetadata, .upload]) { reasons[$0] }
        #expect(missing == [.edit, .upload], "Fetch Metadata follows from Edit")
        #expect(FeatureAvailability.summary(missing) == "Edit and Upload aren’t available to this account.")
        #expect(FeatureAvailability.summary([.upload]) == "Upload isn’t available to this account.")
        #expect(FeatureAvailability.summary([]) == nil)
    }

    /// The app's gates and the explanations agree: a feature hidden by `mayEditBooks` or
    /// `showsAdmin` always has a reason.
    @MainActor
    @Test func hiddenFeaturesAlwaysHaveAReason() throws {
        for edit in [false, true] {
            for singleFieldEdits in [false, true, nil] as [Bool?] {
                let info = AccountPermissions(isAdmin: edit, canUpload: false, canEdit: edit, canDelete: nil, canDownload: true)
                let capabilities = ServerCapabilities(serverVersion: "CWA/v4.0.8", singleFieldEdits: singleFieldEdits, cwaAdminRoutes: singleFieldEdits)
                let mayEdit = info.canEdit != false && capabilities.singleFieldEdits != false
                let reason = FeatureAvailability.of(.edit, permissions: info, capabilities: capabilities, shelfOptions: nil).reason
                #expect(mayEdit == (reason == nil), "edit \(edit), routes \(String(describing: singleFieldEdits))")
                let showsAdmin = info.isAdmin && capabilities.cwaAdminRoutes != false
                let adminReason = FeatureAvailability.of(.admin, permissions: info, capabilities: capabilities, shelfOptions: nil).reason
                #expect(showsAdmin == (adminReason == nil))
            }
        }
    }
}
