// swift-tools-version: 6.2
import PackageDescription

/// Finds the panels of a comic page, in reading order. No UI, no store, no third-party code.
/// `panelbench` scores the detector on the labelled pages and draws its result (macOS only).
let package = Package(
    name: "PanelKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "PanelKit", targets: ["PanelKit"]),
    ],
    targets: [
        // Optimised in debug builds too: the pixel loops are unusably slow otherwise. (Unsafe
        // flags are allowed because the package is local.)
        .target(name: "PanelKit", swiftSettings: [
            .swiftLanguageMode(.v6),
            .unsafeFlags(["-O"], .when(configuration: .debug)),
        ]),
        .executableTarget(name: "panelbench", dependencies: ["PanelKit"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "PanelKitTests", dependencies: ["PanelKit"], swiftSettings: [.swiftLanguageMode(.v6)]),
    ]
)
