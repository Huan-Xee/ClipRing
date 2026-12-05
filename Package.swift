// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PasteBack",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "PasteBack", targets: ["PasteBack"])],
    targets: [
        .executableTarget(name: "PasteBack"),
        .testTarget(name: "PasteBackTests", dependencies: ["PasteBack"])
    ]
)
