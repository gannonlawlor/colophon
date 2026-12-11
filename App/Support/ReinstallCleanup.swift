import Foundation

/// Removes a sign-in left in the Keychain by an earlier installation.
///
/// iOS keeps Keychain items when an app is deleted, while the app's own defaults and the App
/// Group container (the library database) go with it. Without this, deleting Colophon would leave
/// the password, session cookies, header values and Kobo token on the device, and a reinstall
/// would sign in again by itself. A marker in the app's own defaults tells a later launch of the
/// same installation from the first launch after a reinstall; a library database without the
/// marker is an update from a build before the marker existed, whose sign-in is kept.
enum ReinstallCleanup {
    static let markerKey = "install.marker"

    enum Decision: Equatable {
        /// A later launch of this installation: nothing to do.
        case keep
        /// An update from a build without the marker (the library exists): set the marker.
        case markExisting
        /// A new installation, or a reinstall: delete any stored account, then set the marker.
        case deleteStaleAccount
    }

    static func decide(markerPresent: Bool, libraryExists: Bool) -> Decision {
        if markerPresent { return .keep }
        return libraryExists ? .markExisting : .deleteStaleAccount
    }

    /// Runs before the library database is opened (opening it creates the file).
    static func run(defaults: UserDefaults, libraryURL: URL, accountStore: any AccountStoring) {
        let decision = decide(markerPresent: defaults.bool(forKey: markerKey),
                              libraryExists: FileManager.default.fileExists(atPath: libraryURL.path))
        switch decision {
        case .keep:
            return
        case .markExisting:
            defaults.set(true, forKey: markerKey)
        case .deleteStaleAccount:
            // Only mark when the delete worked, so a locked Keychain is tried again next launch.
            guard (try? accountStore.delete()) != nil else { return }
            defaults.set(true, forKey: markerKey)
        }
    }
}
