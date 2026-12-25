// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CampusNet-AutoConnect",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "CampusNetCore", targets: ["CampusNetCore"]),
        .executable(name: "campusnet", targets: ["campusnet"]),
        .executable(name: "CampusNetChecks", targets: ["CampusNetChecks"])
    ],
    targets: [
        .target(name: "CampusNetCore"),
        .executableTarget(name: "campusnet", dependencies: ["CampusNetCore"]),
        .executableTarget(name: "CampusNetChecks", dependencies: ["CampusNetCore"]),
        .testTarget(name: "CampusNetCoreTests", dependencies: ["CampusNetCore"])
    ]
)
