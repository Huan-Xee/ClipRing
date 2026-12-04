// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClipRing",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "ClipRing", targets: ["ClipRing"])],
    targets: [
        .executableTarget(name: "ClipRing"),
        .testTarget(name: "ClipRingTests", dependencies: ["ClipRing"])
    ]
)
