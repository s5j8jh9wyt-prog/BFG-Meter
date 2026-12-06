// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BFGMeter",
    platforms: [
        // `swift test` on a macOS runner builds for macOS, so the platform
        // needs declaring here too or SwiftUI's ObservableObject/@Published
        // resolve against a 10.13 baseline and fail.
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(name: "BFGCore", targets: ["BFGCore"]),
    ],
    targets: [
        .target(
            name: "BFGCore",
            path: "Sources/BFGCore"
        ),
        .testTarget(
            name: "BFGCoreTests",
            dependencies: ["BFGCore"],
            path: "Tests/BFGCoreTests"
        ),
    ]
)
