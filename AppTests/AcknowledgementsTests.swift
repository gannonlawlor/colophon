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
            #expect(part.licenseText.count > 200, "\(part.id) has its full licence text")
        }
    }

    /// The texts the checkouts lack (fetched by scripts/fetch-third-party-licenses.py).
    @Test func partsCarryTheLicencesTheyReferTo() throws {
        let acknowledgements = try #require(Acknowledgements.load())
        func part(_ id: String) throws -> Acknowledgements.Component {
            try #require(acknowledgements.components.first { $0.id == id }, "\(id)")
        }
        #expect(try part("opendyslexic").licenseText.contains("Creative Commons Legal Code\n\nAttribution 3.0 Unported"), "CC BY 3.0 legal code")
        #expect(try part("opendyslexic").note.contains("Bitstream"), "the missing Bitstream text is named")
        #expect(try part("minizip").licenseText.contains("Permission is granted to anyone to use this software for any purpose"), "zlib licence")
        #expect(try part("hypothesis").licenseText.contains("Hypothes.is Project"))
        #expect(try part("hypothesis").note.contains("v1.1763.0"))
    }

    /// Every npm package Readium's scripts bundle, at the version its lockfile pins, has its text.
    @Test func readiumScriptDependenciesMatchTheCheckout() throws {
        let acknowledgements = try #require(Acknowledgements.load())
        let scripts = try #require(acknowledgements.components.first { $0.id == "readium-scripts" })
        struct Entry: Decodable { var package: String; var licenseText: String }
        let fetched = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: Self.root.appending(path: "scripts/third-party-licenses/npm.json")))
        #expect(fetched.count > 4)
        for entry in fetched {
            #expect(!entry.licenseText.isEmpty, "\(entry.package)")
            #expect(scripts.licenseText.contains(entry.package + " ("), "\(entry.package) in the acknowledgements")
        }
        // Against the checkout (present after `make build`): the direct dependencies at the locked versions.
        let lock = Self.root.appending(path: ".build/DerivedData/SourcePackages/checkouts/swift-toolkit/Sources/Navigator/EPUB/Scripts/pnpm-lock.yaml")
        if let text = try? String(contentsOf: lock, encoding: .utf8) {
            for name in ["@juggle/resize-observer", "approx-string-match", "css-selector-generator", "string.prototype.matchall"] {
                let pattern = try Regex("\\n  '?\(NSRegularExpression.escapedPattern(for: name))'?:\\n    specifier: [^\\n]*\\n    version: ([0-9.]+)")
                let version = try #require(text.firstMatch(of: pattern)?.output[1].substring, "\(name) in the lockfile")
                #expect(scripts.licenseText.contains("\(name)@\(version) ("), "\(name)@\(version)")
            }
        }
    }

    @Test func longLicenceTextsArePagedAtBlankLines() {
        let text = (1...10).map { String(repeating: "\($0)", count: 500) }.joined(separator: "\n\n")
        let blocks = LicenseView.paragraphs(text)
        #expect(blocks.count > 1)
        #expect(blocks.joined(separator: "\n\n") == text)
        #expect(LicenseView.paragraphs("short") == ["short"])
    }

    @Test func versionAndBuildAreShown() {
        #expect(AppVersion.describe(["CFBundleShortVersionString": "0.1", "CFBundleVersion": "7"]) == "0.1 (7)")
        #expect(AppVersion.describe(["CFBundleShortVersionString": "1.0"]) == "1.0")
        #expect(AppVersion.describe(nil) == "?")
        #expect(AppVersion.current.hasPrefix((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "-"))
    }
}
