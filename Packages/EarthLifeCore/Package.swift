// swift-tools-version:5.9
// EarthLifeCore — platform-independent half of the ZMF EarthLife Engine (ELE):
// math, geodesy, ECS, physics, navigation, world data, life simulation,
// economy, family tree, wardrobe, build/buy and save system.
import PackageDescription

let package = Package(
    name: "EarthLifeCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "EarthLifeCore", targets: ["EarthLifeCore"]),
    ],
    targets: [
        .target(
            name: "ELENative",
            path: "Sources/ELENative",
            publicHeadersPath: "include"
        ),
        .target(
            name: "EarthLifeCore",
            dependencies: ["ELENative"],
            path: "Sources/EarthLifeCore"
        ),
        .testTarget(
            name: "EarthLifeCoreTests",
            dependencies: ["EarthLifeCore"],
            path: "Tests/EarthLifeCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
