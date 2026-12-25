// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FujiKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "FujiKit", targets: ["FujiKit"]),
        .executable(name: "fuji", targets: ["fuji"]),
    ],
    targets: [
        .target(
            name: "FujiKit"
        ),
        .executableTarget(
            name: "fuji",
            dependencies: ["FujiKit"],
            exclude: ["Info.plist"]
        ),
        .testTarget(
            name: "FujiKitTests",
            dependencies: ["FujiKit", .target(name: "fuji", condition: .when(platforms: [.macOS]))],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
