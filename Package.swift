// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BirdieBook",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "BirdieBook", dependencies: ["LASzip"]),
        // Reads LiDAR point clouds. Version 3.5.0 of https://github.com/laszip/laszip, unchanged but for the include paths.
        .target(name: "LASzip", exclude: ["COPYING.txt"], cxxSettings: [.define("LASZIPDLL_EXPORTS"), .headerSearchPath("include/laszip"), .headerSearchPath(".")]),
    ],
    cxxLanguageStandard: .cxx17
)
