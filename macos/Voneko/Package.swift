// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Voneko",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Voneko", targets: ["Voneko"]),
        .library(name: "VonekoKit", targets: ["VonekoKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1"),
    ],
    targets: [
        // Talks to vonekod over its owner-only Unix socket: HTTP/1.1, JSON, SSE.
        .target(name: "VonekoKit"),
        .executableTarget(
            name: "Voneko",
            dependencies: ["VonekoKit", .product(name: "Sparkle", package: "Sparkle")],
            resources: [.process("Resources")],
            linkerSettings: [
                // SwiftPM records the deployment target (15.0) as the SDK
                // version, which makes macOS run the app in compatibility mode
                // with the pre-26 appearance. Declare the 26 SDK so the system
                // applies the current design (Liquid Glass sidebar, toolbar,
                // controls). The binary still runs on macOS 15.
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "15.0", "-Xlinker", "26.0"]),
                // Where build-app.sh puts Sparkle.framework.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(name: "VonekoKitTests", dependencies: ["VonekoKit"]),
        .testTarget(name: "VonekoTests", dependencies: ["Voneko", "VonekoKit"]),
    ]
)
