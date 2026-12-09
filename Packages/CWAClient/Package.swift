// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CWAClient",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "CWAClient", targets: ["CWAClient"]),
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.14.8"),
    ],
    targets: [
        .target(
            name: "CWAClient",
            dependencies: [.product(name: "SwiftSoup", package: "SwiftSoup")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "CWAClientTests",
            dependencies: ["CWAClient"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Opt-in: runs against the live local test server. Every test is skipped unless
        // CWA_CONTRACT_URL is set and the server answers. See scripts/test-contract.sh.
        .testTarget(
            name: "CWAClientContractTests",
            dependencies: ["CWAClient"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
