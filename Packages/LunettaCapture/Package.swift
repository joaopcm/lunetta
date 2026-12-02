// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LunettaCapture",
    platforms: [.macOS(.v15)],
    products: [.library(name: "LunettaCapture", targets: ["LunettaCapture"])],
    dependencies: [
        .package(path: "../LunettaCore"),
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode", exact: "1.6.0"),
    ],
    targets: [
        .target(name: "LunettaCapture", dependencies: ["LunettaCore", .product(name: "libwebp", package: "libwebp-Xcode")]),
        .testTarget(name: "LunettaCaptureTests", dependencies: ["LunettaCapture"], resources: [.copy("Fixtures")]),
    ]
)
