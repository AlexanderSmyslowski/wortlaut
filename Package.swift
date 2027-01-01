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
        .library(name: "WortlautDiarization", targets: ["WortlautDiarization"]),
        .executable(name: "WortlautMac", targets: ["WortlautMac"]),
    ],
    targets: [
        .target(
            name: "WortlautCore",
            path: "Sources/WortlautCore"
        ),
        .target(
            name: "WortlautDiarization",
            dependencies: ["WortlautCore"],
            path: "Sources/WortlautDiarization",
            resources: [
                .copy("Resources/Diarization"),
            ]
        ),
        .executableTarget(
            name: "WortlautMac",
            dependencies: ["WortlautCore", "WortlautDiarization"],
            path: "Sources/WortlautMac"
        ),
        .testTarget(
            name: "WortlautCoreTests",
            dependencies: ["WortlautCore", "WortlautDiarization"],
            path: "Tests/WortlautCoreTests"
        ),
    ]
)
