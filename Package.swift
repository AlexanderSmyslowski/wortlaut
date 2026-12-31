// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Wortlaut",
    defaultLocalization: "de",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(name: "WortlautCore", targets: ["WortlautCore"]),
        .executable(name: "WortlautMac", targets: ["WortlautMac"]),
    ],
    targets: [
        .target(
            name: "WortlautCore",
            path: "Sources/WortlautCore"
        ),
        .executableTarget(
            name: "WortlautMac",
            dependencies: ["WortlautCore"],
            path: "Sources/WortlautMac"
        ),
        .testTarget(
            name: "WortlautCoreTests",
            dependencies: ["WortlautCore"],
            path: "Tests/WortlautCoreTests"
        ),
    ]
)
