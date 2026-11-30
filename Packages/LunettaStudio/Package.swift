// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LunettaStudio",
    platforms: [.macOS(.v15)],
    products: [.library(name: "LunettaStudio", targets: ["LunettaStudio"])],
    dependencies: [.package(path: "../LunettaCore"), .package(path: "../LunettaUI")],
    targets: [
        .target(name: "LunettaStudio", dependencies: ["LunettaCore", "LunettaUI"]),
        .executableTarget(name: "RenderBenchmark", dependencies: ["LunettaStudio", "LunettaCore"]),
        .testTarget(name: "LunettaStudioTests", dependencies: ["LunettaStudio"]),
    ]
)
