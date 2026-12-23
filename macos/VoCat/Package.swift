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
        .executableTarget(
            name: "VoCat",
            dependencies: ["VoCatKit"],
            resources: [.process("Resources")],
            linkerSettings: [
                // SwiftPM records the deployment target (15.0) as the SDK
                // version, which makes macOS run the app in compatibility mode
                // with the pre-26 appearance. Declare the 26 SDK so the system
                // applies the current design (Liquid Glass sidebar, toolbar,
                // controls). The binary still runs on macOS 15.
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "15.0", "-Xlinker", "26.0"]),
            ]
        ),
        .testTarget(name: "VoCatKitTests", dependencies: ["VoCatKit"]),
        .testTarget(name: "VoCatTests", dependencies: ["VoCat", "VoCatKit"]),
    ]
)
