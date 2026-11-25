// swift-tools-version:5.9
import PackageDescription

// The app's logic without any UI: the Instagram and X clients, follower
// snapshots and what they say, the batch runner, export and import. The app
// target compiles these sources directly; this package exists so they can be
// tested with `swift test` (on a Mac or on Linux).
let package = Package(
    name: "KSocialCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "KSocialCore", targets: ["KSocialCore"]),
    ],
    targets: [
        .target(name: "KSocialCore"),
        .testTarget(name: "KSocialCoreTests", dependencies: ["KSocialCore"]),
    ]
)
