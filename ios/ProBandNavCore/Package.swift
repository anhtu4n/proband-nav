// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ProBandNavCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "ProBandNavCore", targets: ["ProBandNavCore"])
    ],
    targets: [
        .target(
            name: "ProBandNavCore",
            path: "Sources/ProBandNavCore"
        ),
        .testTarget(
            name: "ProBandNavCoreTests",
            dependencies: ["ProBandNavCore"],
            path: "Tests/ProBandNavCoreTests"
        )
    ]
)
