// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PasteBack",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "PasteBack", targets: ["PasteBack"])],
    targets: [
        .executableTarget(name: "PasteBack", resources: [.process("Localization")]),
        .testTarget(name: "PasteBackTests", dependencies: ["PasteBack"])
    ]
)
