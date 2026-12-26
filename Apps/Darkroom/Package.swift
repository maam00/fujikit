// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Darkroom", platforms: [.macOS(.v15)],
    dependencies: [.package(name: "FujiKit", path: "../..")],
    targets: [
        .executableTarget(name: "Darkroom", dependencies: [.product(name: "FujiKit", package: "FujiKit")]),
        .testTarget(name: "DarkroomTests", dependencies: ["Darkroom", .product(name: "FujiKit", package: "FujiKit")])
    ]
)
