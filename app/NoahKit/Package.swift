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
    ],
    targets: [
        .target(
            name: "NoahKit",
            dependencies: [
                "PaneKit",
                .product(name: "NoahProtocol", package: "NoahCore"),
            ],
            resources: [
                .process("Assets.xcassets"),
            ]
        ),
        .testTarget(
            name: "NoahKitTests",
            dependencies: ["NoahKit", "PaneKit"]
        ),
        // The window of workspaces, tabs and panes. It knows nothing of Noah, and is its own module to keep it so.
        .target(
            name: "PaneKit"
        ),
        .testTarget(
            name: "PaneKitTests",
            dependencies: ["PaneKit"]
        ),
    ]
)
