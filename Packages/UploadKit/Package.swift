// swift-tools-version: 6.2
import PackageDescription

/// Uploads shared by the app and the share extension: the App Group inbox, streaming multipart
/// bodies to a file, and the background URLSession. No database: the extension never writes GRDB.
let package = Package(
    name: "UploadKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "UploadKit", targets: ["UploadKit"]),
    ],
    dependencies: [
        .package(path: "../CWAClient"),
    ],
    targets: [
        .target(
            name: "UploadKit",
            dependencies: [.product(name: "CWAClient", package: "CWAClient")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "UploadKitTests",
            dependencies: ["UploadKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Opt-in: uploads to the live local test server and deletes the book again as admin.
        // Skipped unless CWA_CONTRACT_URL and the admin account are set (scripts/test-contract.sh).
        .testTarget(
            name: "UploadKitContractTests",
            dependencies: ["UploadKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
