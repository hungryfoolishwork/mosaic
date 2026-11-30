// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "NoahKit",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "NoahKit", targets: ["NoahKit"]),
    ],
    dependencies: [
        .package(path: "../NoahCore"),
        .package(path: "../PaneKit"),
    ],
    targets: [
        .target(
            name: "NoahKit",
            dependencies: [
                .product(name: "NoahProtocol", package: "NoahCore"),
                .product(name: "PaneKit", package: "PaneKit"),
            ],
            resources: [
                .process("Assets.xcassets"),
            ]
        ),
        .testTarget(
            name: "NoahKitTests",
            dependencies: [
                "NoahKit",
                .product(name: "PaneKit", package: "PaneKit"),
            ]
        ),
    ]
)
