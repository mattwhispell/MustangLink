// swift-tools-version: 5.9
import PackageDescription

// The adapter protocol, kept free of iOS frameworks so `swift test` can run it without a simulator.
let package = Package(
    name: "DashCore",
    platforms: [.iOS("26.0"), .macOS("14.0")],
    products: [.library(name: "DashCore", targets: ["DashCore"])],
    targets: [
        .target(name: "DashCore"),
        .testTarget(name: "DashCoreTests", dependencies: ["DashCore"]),
    ]
)
