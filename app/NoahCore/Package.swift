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
        .executable(name: "noah-agent", targets: ["noah-agent"]),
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
        // What makes a Claude Code session a folder's agent: a channel the session loads, which talks to the host.
        .target(
            name: "NoahAgent",
            dependencies: [
                "NoahCore",
                "NoahProtocol",
            ]
        ),
        // The helper Claude Code runs. The apps link none of it.
        .executableTarget(
            name: "noah-agent",
            dependencies: [
                "NoahAgent",
                "NoahCore",
            ]
        ),
        // A throwaway chat client in the terminal, for trying a session before the app can show one.
        .executableTarget(
            name: "agent-console",
            dependencies: [
                "NoahCore",
                "NoahProtocol",
            ]
        ),
        .testTarget(
            name: "NoahCoreTests",
            dependencies: [
                "NoahAgent",
                "NoahCore",
                "NoahIroh",
                "NoahProtocol",
                .product(name: "IrohLib", package: "iroh-ffi"),
            ]
        ),
    ]
)
