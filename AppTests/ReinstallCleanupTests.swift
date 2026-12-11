import Foundation
import Testing
@testable import Colophon

/// Deleting the app must not leave the sign-in in the Keychain for a reinstall to find.
@Suite("reinstall cleanup")
struct ReinstallCleanupTests {
    private func account() -> StoredAccount {
        StoredAccount(serverURL: "http://cwa.test", username: "editor", password: "secret", customHeaders: [])
    }

    private func missingLibrary() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("absent-\(UUID().uuidString).sqlite")
    }

    @Test func decisions() {
        #expect(ReinstallCleanup.decide(markerPresent: true, libraryExists: true) == .keep)
        #expect(ReinstallCleanup.decide(markerPresent: true, libraryExists: false) == .keep)
        #expect(ReinstallCleanup.decide(markerPresent: false, libraryExists: true) == .markExisting)
        #expect(ReinstallCleanup.decide(markerPresent: false, libraryExists: false) == .deleteStaleAccount)
    }

    @Test func aReinstallForgetsTheAccountLeftInTheKeychain() throws {
        let defaults = freshDefaults()
        let store = InMemoryAccountStore(account())
        ReinstallCleanup.run(defaults: defaults, libraryURL: missingLibrary(), accountStore: store)
        #expect(try store.load() == nil)
        #expect(defaults.bool(forKey: ReinstallCleanup.markerKey))
        // Signing in afterwards and relaunching keeps the account.
        try store.save(account())
        ReinstallCleanup.run(defaults: defaults, libraryURL: missingLibrary(), accountStore: store)
        #expect(try store.load() != nil)
    }

    @Test func anUpdateFromABuildWithoutTheMarkerKeepsTheAccount() throws {
        let defaults = freshDefaults()
        let store = InMemoryAccountStore(account())
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString).sqlite")
        try Data().write(to: library)
        defer { try? FileManager.default.removeItem(at: library) }
        ReinstallCleanup.run(defaults: defaults, libraryURL: library, accountStore: store)
        #expect(try store.load() != nil)
        #expect(defaults.bool(forKey: ReinstallCleanup.markerKey))
    }
}
