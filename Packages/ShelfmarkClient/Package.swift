// swift-tools-version: 6.2
import PackageDescription

// Client for a Shelfmark v1.8.0 server (docs/SHELFMARK_API_NOTES.md). Independent of CWAClient
// and dependency-free. The app links it only in configurations that define SHELFMARK.
let package = Package(
    name: "ShelfmarkClient",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ShelfmarkClient", targets: ["ShelfmarkClient"]),
    ],
    targets: [
        .target(
            name: "ShelfmarkClient",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ShelfmarkClientTests",
            dependencies: ["ShelfmarkClient"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Opt-in: runs against the local Shelfmark test server. Every test is skipped unless
        // SHELFMARK_CONTRACT_URL is set and the server answers. See scripts/test-contract.sh.
        .testTarget(
            name: "ShelfmarkClientContractTests",
            dependencies: ["ShelfmarkClient"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
