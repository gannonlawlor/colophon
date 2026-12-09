// swift-tools-version: 6.2
import PackageDescription

// Client for a Shelfmark v1.8.0 server (docs/SHELFMARK_API_NOTES.md). Independent of CWAClient
// and dependency-free.
//
// The app does not link this package: it compiles these sources into its own module, and every
// file is wrapped in `#if SHELFMARK`, so the Store configuration (no SHELFMARK condition) builds
// them to nothing (docs/DISTRIBUTION.md). The package defines SHELFMARK for its own builds.
let shelfmark: [SwiftSetting] = [.swiftLanguageMode(.v6), .define("SHELFMARK")]
let package = Package(
    name: "ShelfmarkClient",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ShelfmarkClient", targets: ["ShelfmarkClient"]),
    ],
    targets: [
        .target(
            name: "ShelfmarkClient",
            swiftSettings: shelfmark
        ),
        .testTarget(
            name: "ShelfmarkClientTests",
            dependencies: ["ShelfmarkClient"],
            swiftSettings: shelfmark
        ),
        // Opt-in: runs against the local Shelfmark test server. Every test is skipped unless
        // SHELFMARK_CONTRACT_URL is set and the server answers. See scripts/test-contract.sh.
        .testTarget(
            name: "ShelfmarkClientContractTests",
            dependencies: ["ShelfmarkClient"],
            swiftSettings: shelfmark
        ),
    ]
)
