// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "MosaicCore",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "MosaicCore", targets: ["MosaicCore"]),
        .library(name: "MosaicProtocol", targets: ["MosaicProtocol"]),
        .library(name: "MosaicIroh", targets: ["MosaicIroh"]),
        .executable(name: "mosaic-host", targets: ["mosaic-host"]),
        .executable(name: "mosaic-agent", targets: ["mosaic-agent"]),
    ],
    dependencies: [
        .package(url: "https://github.com/n0-computer/iroh-ffi", from: "1.2.0"),
    ],
    targets: [
        // What a host and its clients say to each other. It depends on nothing, so neither side leaks into it.
        .target(
            name: "MosaicProtocol",
        ),
        // The host, and a client's session with one.
        .target(
            name: "MosaicCore",
            dependencies: [
                "MosaicProtocol",
            ]
        ),
        // Connections between devices. Its own target, so only code that needs the network links Iroh.
        .target(
            name: "MosaicIroh",
            dependencies: [
                "MosaicCore",
                "MosaicProtocol",
                .product(name: "IrohLib", package: "iroh-ffi"),
            ]
        ),
        // The host as a program of its own, which launchd keeps running.
        .executableTarget(
            name: "mosaic-host",
            dependencies: [
                "MosaicCore",
                "MosaicIroh",
                "MosaicProtocol",
            ]
        ),
        // What makes a Claude Code session a folder's agent: a channel the session loads, which talks to the host.
        .target(
            name: "MosaicAgent",
            dependencies: [
                "MosaicCore",
                "MosaicProtocol",
            ]
        ),
        // The helper Claude Code runs. The apps link none of it.
        .executableTarget(
            name: "mosaic-agent",
            dependencies: [
                "MosaicAgent",
                "MosaicCore",
            ]
        ),
        .testTarget(
            name: "MosaicCoreTests",
            dependencies: [
                "MosaicAgent",
                "MosaicCore",
                "MosaicIroh",
                "MosaicProtocol",
                .product(name: "IrohLib", package: "iroh-ffi"),
            ]
        ),
    ]
)
