// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Decal",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "Decal", path: "Sources/Decal")
    ]
)
