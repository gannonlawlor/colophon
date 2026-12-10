import Foundation
import Testing
@testable import Colophon

@Suite("acknowledgements")
struct AcknowledgementsTests {
    /// The repository root, from this file's path (the tests run on the Mac's simulator).
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    struct Resolved: Decodable {
        struct Pin: Decodable {
            struct State: Decodable { var version: String? }
            var identity: String
            var state: State
        }
        var pins: [Pin]
    }

    @Test func everyResolvedPackageHasAnAcknowledgementWithItsVersion() throws {
        let url = Self.root.appending(path: "Colophon.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let resolved = try JSONDecoder().decode(Resolved.self, from: Data(contentsOf: url))
        #expect(!resolved.pins.isEmpty)
        let acknowledgements = try #require(Acknowledgements.load())
        let byID = Dictionary(uniqueKeysWithValues: acknowledgements.packages.map { ($0.id, $0) })
        for pin in resolved.pins {
            let entry = byID[pin.identity]
            #expect(entry != nil, "No acknowledgement for \(pin.identity): run scripts/update-acknowledgements.py")
            #expect(entry?.version == pin.state.version,
                    "\(pin.identity) is \(pin.state.version ?? "?") but acknowledged as \(entry?.version ?? "nothing"): run scripts/update-acknowledgements.py")
        }
    }

    @Test func everyShippedPackageAndPartHasItsLicenceText() throws {
        let acknowledgements = try #require(Acknowledgements.load())
        let shipped = Set(acknowledgements.shippedPackages.map(\.id))
        for name in ["swift-toolkit", "nuke", "grdb.swift", "swiftsoup"] {
            #expect(shipped.contains(name), "\(name)")
        }
        for package in acknowledgements.shippedPackages {
            #expect(package.licenseText.count > 200, "\(package.id)")
        }
        let dyslexic = try #require(acknowledgements.components.first { $0.id == "opendyslexic" })
        #expect(dyslexic.partOf == "swift-toolkit")
        #expect(dyslexic.licenseText.contains("Creative Commons Attribution 3.0"))
        for part in acknowledgements.components {
            #expect(shipped.contains(part.partOf), "\(part.id) belongs to a package that is shown")
        }
    }

    @Test func versionAndBuildAreShown() {
        #expect(AppVersion.describe(["CFBundleShortVersionString": "0.1", "CFBundleVersion": "7"]) == "0.1 (7)")
        #expect(AppVersion.describe(["CFBundleShortVersionString": "1.0"]) == "1.0")
        #expect(AppVersion.describe(nil) == "?")
        #expect(AppVersion.current.hasPrefix((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "-"))
    }
}
