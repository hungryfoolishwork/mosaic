// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "PanelKit",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "PanelKit", targets: ["PanelKit"]),
    ],
    targets: [
        .target(
            name: "PanelKit"
        ),
        .testTarget(
            name: "PanelKitTests",
            dependencies: ["PanelKit"]
        ),
    ]
)
