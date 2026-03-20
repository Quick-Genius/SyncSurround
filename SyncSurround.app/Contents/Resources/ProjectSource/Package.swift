// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "SyncSurround",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "SyncSurroundApp", targets: ["SyncSurroundApp"]),
        .library(name: "SyncSurroundCore", targets: ["SyncSurroundCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-collections.git", from: "1.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "SyncSurroundApp",
            dependencies: [
                "SyncSurroundCore",
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "Sources/SyncSurroundApp"
        ),
        .target(
            name: "SyncSurroundCore",
            dependencies: [
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Collections", package: "swift-collections"),
            ],
            path: "Sources/SyncSurroundCore"
        ),
        .testTarget(
            name: "SyncSurroundCoreTests",
            dependencies: ["SyncSurroundCore"],
            path: "Tests/SyncSurroundCoreTests"
        ),
    ]
)
