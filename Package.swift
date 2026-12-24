// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PlaylistCrate",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "CrateCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "PlaylistCrate", dependencies: ["CrateCore"]),
        .testTarget(name: "CrateCoreTests", dependencies: ["CrateCore"])
    ]
)
