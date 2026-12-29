// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NetSet",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "NetSetCore", targets: ["NetSetCore"]),
        .library(name: "NetSetEngine", targets: ["NetSetEngine"]),
        .library(name: "NetSetMock", targets: ["NetSetMock"]),
        .library(name: "NetSetTools", targets: ["NetSetTools"]),
        .library(name: "NetSetUI", targets: ["NetSetUI"]),
        .executable(name: "NetSetApp", targets: ["NetSetApp"]),
        .executable(name: "NetSetHelper", targets: ["NetSetHelper"])
    ],
    targets: [
        .target(
            name: "NetSetCore"
        ),
        .target(
            name: "NetSetEngine",
            dependencies: ["NetSetCore"]
        ),
        .target(
            name: "NetSetMock",
            dependencies: ["NetSetCore"]
        ),
        .target(
            name: "NetSetTools",
            dependencies: ["NetSetCore"]
        ),
        .target(
            name: "NetSetUI",
            dependencies: ["NetSetCore", "NetSetMock", "NetSetTools"]
        ),
        .executableTarget(
            name: "NetSetApp",
            dependencies: ["NetSetCore", "NetSetEngine", "NetSetMock", "NetSetTools", "NetSetUI"]
        ),
        .executableTarget(
            name: "NetSetHelper",
            dependencies: ["NetSetCore", "NetSetEngine"]
        ),
        .testTarget(
            name: "NetSetCoreTests",
            dependencies: ["NetSetCore", "NetSetMock"]
        ),
        .testTarget(
            name: "NetSetEngineTests",
            dependencies: ["NetSetCore", "NetSetEngine"]
        ),
        .testTarget(
            name: "NetSetToolsTests",
            dependencies: ["NetSetCore", "NetSetTools"]
        )
    ]
)
