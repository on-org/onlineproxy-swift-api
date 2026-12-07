// swift-tools-version: 5.9
import PackageDescription

// Complete concurrency checking on every toolchain (5.9 language mode); Swift 6 toolchains also build it in
// the Swift 6 language mode in CI (`-Xswiftc -swift-version -Xswiftc 6`).
let strictConcurrency: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

let package = Package(
    name: "OnlineProxy",
    platforms: [.macOS(.v12), .iOS(.v15), .tvOS(.v15), .watchOS(.v8)],
    products: [
        .library(name: "OnlineProxy", targets: ["OnlineProxy"])
    ],
    targets: [
        .target(name: "OnlineProxy", swiftSettings: strictConcurrency),
        .testTarget(
            name: "OnlineProxyTests",
            dependencies: ["OnlineProxy"],
            resources: [.copy("Fixtures")],
            swiftSettings: strictConcurrency
        ),
    ]
)
