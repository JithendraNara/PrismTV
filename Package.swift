// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "PrismTV",
    platforms: [
        .macOS(.v26),
        .iOS(.v18),
        .tvOS(.v18),
        .visionOS(.v2),
    ],
    products: [
        .library(
            name: "StalkerKit",
            targets: ["StalkerKit"]
        ),
        .library(
            name: "PrismTVCore",
            targets: ["PrismTVCore"]
        ),
        .executable(
            name: "PrismTV",
            targets: ["PrismTV"]
        ),
    ],
    dependencies: [
        .package(path: "Packages/AetherEngine"),
    ],
    targets: [
        .target(
            name: "StalkerKit",
            dependencies: []
        ),
        .target(
            name: "PrismTVCore",
            dependencies: [
                "StalkerKit",
                .product(name: "AetherEngine", package: "AetherEngine"),
            ],
            exclude: [
                "Metal",
            ],
            resources: [
                .process("Resources"),
            ]
        ),
        .executableTarget(
            name: "PrismTV",
            dependencies: [
                "StalkerKit",
                "PrismTVCore",
                .product(name: "AetherEngine", package: "AetherEngine"),
            ],
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "StalkerKitTests",
            dependencies: ["StalkerKit"]
        ),
        .testTarget(
            name: "PrismTVTests",
            dependencies: [
                "StalkerKit",
                "PrismTVCore",
                .product(name: "AetherEngine", package: "AetherEngine"),
            ]
        ),
    ]
)
