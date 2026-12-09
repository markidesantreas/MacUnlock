// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UnlockKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "UnlockKit", targets: ["UnlockKit"])],
    targets: [
        .target(name: "UnlockKit"),
        .testTarget(name: "UnlockKitTests", dependencies: ["UnlockKit"]),
    ]
)
