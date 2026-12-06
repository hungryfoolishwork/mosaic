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
        .library(name: "NoahIroh", targets: ["NoahIroh"]),
        .executable(name: "noah-host", targets: ["noah-host"]),
    ],
    dependencies: [
        .package(url: "https://github.com/n0-computer/iroh-ffi", from: "1.2.0"),
    ],
    targets: [
        // What a host and its clients say to each other. It depends on nothing, so neither side leaks into it.
        .target(
            name: "NoahProtocol",
        ),
        // The host, and a client's session with one.
        .target(
            name: "NoahCore",
            dependencies: [
                "NoahProtocol",
            ]
        ),
        // Connections between devices. Its own target, so only code that needs the network links Iroh.
        .target(
            name: "NoahIroh",
            dependencies: [
                "NoahCore",
                "NoahProtocol",
                .product(name: "IrohLib", package: "iroh-ffi"),
            ]
        ),
        // The host as a program of its own, which launchd keeps running.
        .executableTarget(
            name: "noah-host",
            dependencies: [
                "NoahCore",
                "NoahIroh",
                "NoahProtocol",
            ]
        ),
        .testTarget(
            name: "NoahCoreTests",
            dependencies: [
                "NoahCore",
                "NoahIroh",
                "NoahProtocol",
                .product(name: "IrohLib", package: "iroh-ffi"),
            ]
        ),
    ]
)
