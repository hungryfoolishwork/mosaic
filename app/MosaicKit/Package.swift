// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "MosaicKit",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "MosaicKit", targets: ["MosaicKit"]),
    ],
    dependencies: [
        .package(path: "../MosaicCore"),

        // Tree-sitter, for MosaicEditor
        .package(url: "https://github.com/tree-sitter/swift-tree-sitter", branch: "main"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-bash", from: Version(0, 25, 1)),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", from: Version(0, 24, 8)),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-markdown", from: Version(0, 5, 3)),
        .package(url: "https://github.com/alex-pinkus/tree-sitter-swift", branch: "with-generated-files"),
    ],
    targets: [
        .target(
            name: "MosaicKit",
            dependencies: [
                "PaneKit",
                "MosaicEditor",
                .product(name: "MosaicCore", package: "MosaicCore"),
                .product(name: "MosaicIroh", package: "MosaicCore"),
                .product(name: "MosaicProtocol", package: "MosaicCore"),
            ],
            resources: [
                .process("Assets.xcassets"),
            ]
        ),
        .testTarget(
            name: "MosaicKitTests",
            dependencies: [
                "MosaicKit",
                "PaneKit",
                .product(name: "MosaicCore", package: "MosaicCore"),
                .product(name: "MosaicProtocol", package: "MosaicCore"),
            ]
        ),
        // The window of workspaces, tabs and panes. It knows nothing of Mosaic, and is its own module to keep it so.
        .target(
            name: "PaneKit"
        ),
        .testTarget(
            name: "PaneKitTests",
            dependencies: ["PaneKit"]
        ),
        // The text editor: a string in, a string out, with syntax colors. It knows nothing of files.
        .target(
            name: "MosaicEditor",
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
            name: "MosaicEditorTests",
            dependencies: ["MosaicEditor"]
        ),
    ]
)
