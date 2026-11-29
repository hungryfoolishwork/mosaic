// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "NoahCore",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "NoahCore", targets: ["NoahCore"]),
        .library(name: "NoahProtocol", targets: ["NoahProtocol"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "NoahProtocol",
        ),
        .target(
            name: "NoahCore",
            dependencies: [
                "NoahProtocol",
            ]
        ),
        .testTarget(
            name: "NoahCoreTests",
            dependencies: [
                "NoahCore",
            ]
        ),
    ]
)
