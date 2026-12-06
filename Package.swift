// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BFGMeter",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(name: "BFGCore", targets: ["BFGCore"]),
        .executable(name: "BFGMeter", targets: ["BFGApp"]),
    ],
    targets: [
        .target(
            name: "BFGCore",
            path: "Sources/BFGCore"
        ),
        .executableTarget(
            name: "BFGApp",
            dependencies: ["BFGCore"],
            path: "Sources/BFGApp"
        ),
        .testTarget(
            name: "BFGCoreTests",
            dependencies: ["BFGCore"],
            path: "Tests/BFGCoreTests"
        ),
    ]
)
