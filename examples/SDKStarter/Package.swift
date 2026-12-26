// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FujiKitStarter",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "FujiKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "FujiKitStarter",
            dependencies: [.product(name: "FujiKit", package: "FujiKit")]
        ),
        .testTarget(
            name: "FujiKitStarterTests",
            dependencies: ["FujiKitStarter", .product(name: "FujiKit", package: "FujiKit")]
        ),
    ]
)
