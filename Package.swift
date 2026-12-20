// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DropForge",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "ForgeCore"),
        .executableTarget(name: "ForgeWorker", dependencies: ["ForgeCore"]),
        .executableTarget(name: "DropForge", dependencies: ["ForgeCore"]),
        .testTarget(name: "ForgeCoreTests", dependencies: ["ForgeCore"])
    ],
    swiftLanguageModes: [.v6]
)
