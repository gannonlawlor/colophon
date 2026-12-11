// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LibraryStore",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        // GRDB schema, migrations, queries and observation. No networking.
        .library(name: "LibraryStore", targets: ["LibraryStore"]),
        // Sync engine: CWAClient → LibraryStore.
        .library(name: "LibrarySync", targets: ["LibrarySync"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
        .package(path: "../CWAClient"),
    ],
    targets: [
        .target(
            name: "LibraryStore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "LibrarySync",
            dependencies: ["LibraryStore", .product(name: "CWAClient", package: "CWAClient")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "LibraryStoreTests",
            dependencies: ["LibraryStore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "LibrarySyncTests",
            dependencies: ["LibrarySync", "LibraryStore", .product(name: "CWAClient", package: "CWAClient")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Opt-in: runs against the live local test server (the write self-check). Every test is
        // skipped unless CWA_CONTRACT_URL is set and the server answers. See scripts/test-contract.sh.
        .testTarget(
            name: "LibrarySyncContractTests",
            dependencies: ["LibrarySync", "LibraryStore", .product(name: "CWAClient", package: "CWAClient")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Opt-in: large-library sync measurements against a disposable server (make bench-sync,
        // docs/PERFORMANCE.md). Skipped unless CWA_BENCH_URL is set.
        .testTarget(
            name: "LibrarySyncBenchmarks",
            dependencies: ["LibrarySync", "LibraryStore", .product(name: "CWAClient", package: "CWAClient")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
