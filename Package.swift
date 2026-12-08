// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ApplePhotosBridge",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "photos-bridge", targets: ["PhotosBridgeCLI"])],
    targets: [
        .target(name: "PhotosBridgeCore"),
        .executableTarget(name: "PhotosBridgeCLI", dependencies: ["PhotosBridgeCore"]),
        .testTarget(name: "PhotosBridgeCoreTests", dependencies: ["PhotosBridgeCore"])
    ]
)
