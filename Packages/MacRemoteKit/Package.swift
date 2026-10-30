// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacRemoteKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MacRemoteKit", targets: ["MacRemoteKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/stasel/WebRTC.git", .upToNextMajor(from: "155.0.0")),
    ],
    targets: [
        .target(
            name: "MacRemoteKit",
            dependencies: [.product(name: "WebRTC", package: "WebRTC")],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "MacRemoteKitTests", dependencies: ["MacRemoteKit"]),
        // Catalog and source lint; deliberately no dependencies (no WebRTC), reads files via #filePath.
        .testTarget(name: "LocalizationTests"),
    ]
)
