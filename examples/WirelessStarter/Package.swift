// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FujiWirelessStarter",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "FujiKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "FujiWirelessStarter",
            dependencies: [.product(name: "FujiKit", package: "FujiKit")]
        ),
        .testTarget(
            name: "FujiWirelessStarterTests",
            dependencies: ["FujiWirelessStarter", .product(name: "FujiKit", package: "FujiKit")]
        ),
    ]
)
