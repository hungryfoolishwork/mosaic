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

        // Tree-sitter, for NoahEditor
        .package(url: "https://github.com/tree-sitter/swift-tree-sitter", branch: "main"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-bash", from: Version(0, 25, 1)),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", from: Version(0, 24, 8)),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-markdown", from: Version(0, 5, 3)),
        .package(url: "https://github.com/alex-pinkus/tree-sitter-swift", branch: "with-generated-files"),
    ],
    targets: [
        .target(
            name: "NoahKit",
            dependencies: [
                "PaneKit",
                "NoahEditor",
                .product(name: "NoahCore", package: "NoahCore"),
                .product(name: "NoahIroh", package: "NoahCore"),
                .product(name: "NoahProtocol", package: "NoahCore"),
            ],
            resources: [
                .process("Assets.xcassets"),
            ]
        ),
        .testTarget(
            name: "NoahKitTests",
            dependencies: [
                "NoahKit",
                "PaneKit",
                .product(name: "NoahCore", package: "NoahCore"),
                .product(name: "NoahProtocol", package: "NoahCore"),
            ]
        ),
        // The window of workspaces, tabs and panes. It knows nothing of Noah, and is its own module to keep it so.
        .target(
            name: "PaneKit"
        ),
        .testTarget(
            name: "PaneKitTests",
            dependencies: ["PaneKit"]
        ),
        // The text editor: a string in, a string out, with syntax colors. It knows nothing of files.
        .target(
            name: "NoahEditor",
            dependencies: [
                .product(name: "SwiftTreeSitter", package: "swift-tree-sitter"),
                .product(name: "SwiftTreeSitterLayer", package: "swift-tree-sitter"),
                .product(name: "TreeSitterBash", package: "tree-sitter-bash"),
                .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
                .product(name: "TreeSitterMarkdown", package: "tree-sitter-markdown"),
                .product(name: "TreeSitterSwift", package: "tree-sitter-swift"),
            ],
            resources: [
                .process("Themes"),
                .copy("Queries"),
            ]
        ),
        .testTarget(
            name: "NoahEditorTests",
            dependencies: ["NoahEditor"]
        ),
    ]
)
