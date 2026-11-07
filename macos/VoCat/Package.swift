// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoCat",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "VoCat", targets: ["VoCat"]),
        .library(name: "VoCatKit", targets: ["VoCatKit"]),
    ],
    targets: [
        // Talks to vocatd over its owner-only Unix socket: HTTP/1.1, JSON, SSE.
        .target(name: "VoCatKit"),
        .executableTarget(name: "VoCat", dependencies: ["VoCatKit"]),
        .testTarget(name: "VoCatKitTests", dependencies: ["VoCatKit"]),
    ]
)
