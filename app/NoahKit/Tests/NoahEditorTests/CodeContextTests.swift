import Foundation
import Testing
import SwiftTreeSitter
import SwiftTreeSitterLayer
import TreeSitterMarkdown
import TreeSitterMarkdownInline
@testable import NoahEditor

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Anchor for locating the built products directory: grammar query bundles
/// sit next to the .xctest bundle, but SwiftTreeSitter's automatic lookup
/// goes through `Bundle.main`, which is the test *runner* here.
private final class BundleFinder {}

private func queriesURL(bundle: String) -> URL {
    let products = Bundle(for: BundleFinder.self).bundleURL.deletingLastPathComponent()
    let root = products.appendingPathComponent("\(bundle).bundle")
    let short = root.appendingPathComponent("queries")
    if FileManager.default.fileExists(atPath: short.path) { return short }
    return root.appendingPathComponent("Contents/Resources/queries")
}

private let markdownLanguage = try! LanguageConfiguration(
    tree_sitter_markdown(),
    name: "Markdown",
    queriesURL: queriesURL(bundle: "TreeSitterMarkdown_TreeSitterMarkdown")
)

private let markdownInlineLanguage = try! LanguageConfiguration(
    tree_sitter_markdown_inline(),
    name: "MarkdownInline",
    queriesURL: queriesURL(bundle: "TreeSitterMarkdown_TreeSitterMarkdownInline")
)

/// Builds a Markdown highlighter over `fixture` (caret marked with "•",
/// which never appears in the fixtures' syntax) and reports whether the
/// caret position is a code context.
@MainActor
private func codeContext(_ fixture: String) -> Bool {
    let ns = fixture as NSString
    let caret = ns.range(of: "•").location
    let text = ns.replacingCharacters(in: NSRange(location: caret, length: 1), with: "")

    let contentStorage = NSTextContentStorage()
    let layoutManager = NSTextLayoutManager()
    contentStorage.addTextLayoutManager(layoutManager)

    let layerConfiguration = LanguageLayer.Configuration(languageProvider: { name in
        switch name.lowercased() {
        case "markdown_inline", "markdown-inline": markdownInlineLanguage
        default: nil
        }
    })
    let highlighter = try! DocumentHighlighter(
        layoutManager: layoutManager,
        contentStorage: contentStorage,
        theme: .defaultTheme,
        language: markdownLanguage,
        layerConfiguration: layerConfiguration
    )
    guard let storage = contentStorage.textStorage else { fatalError() }
    storage.delegate = highlighter
    storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
    return highlighter.isCodeContext(at: caret)
}

// Prose

@Test @MainActor func paragraphIsProse() {
    #expect(!codeContext("Hello there•, world."))
}

@Test @MainActor func headingIsProse() {
    #expect(!codeContext("# A heading•\n\nBody text.\n"))
}

@Test @MainActor func listItemIsProse() {
    #expect(!codeContext("- item one•\n- item two\n"))
}

@Test @MainActor func emptyDocumentIsProse() {
    #expect(!codeContext("•"))
}

@Test @MainActor func afterClosedSpanIsProse() {
    #expect(!codeContext("Run `wild sync` •now.\n"))
}

// Code blocks

@Test @MainActor func fencedBlockIsCode() {
    #expect(codeContext("Before\n\n```swift\nlet x• = 1\n```\n\nAfter\n"))
}

@Test @MainActor func fenceWithoutInfoStringIsCode() {
    #expect(codeContext("```\nplain fence•\n```\n"))
}

@Test @MainActor func unclosedFenceAtDocumentEndIsCode() {
    #expect(codeContext("Notes\n\n```sh\nwild sync --json•"))
}

@Test @MainActor func fenceInfoStringIsCode() {
    #expect(codeContext("```swi•ft\ncode\n```\n"))
}

@Test @MainActor func indentedBlockIsCode() {
    #expect(codeContext("Paragraph.\n\n    indented code•\n"))
}

@Test @MainActor func frontMatterIsCode() {
    #expect(codeContext("---\ntitle: notes•\n---\n\nBody.\n"))
}

// Inline

@Test @MainActor func codeSpanIsCode() {
    #expect(codeContext("Run `keep sy•nc` now.\n"))
}

@Test @MainActor func openBacktickSpanIsCode() {
    #expect(codeContext("Run `keep sy•\n"))
}

@Test @MainActor func escapedBacktickIsProse() {
    #expect(!codeContext("A literal \\` backtick here•\n"))
}

@Test @MainActor func linkDestinationIsCode() {
    #expect(codeContext("See [docs](https://exa•mple.com) for more.\n"))
}

@Test @MainActor func linkLabelIsProse() {
    #expect(!codeContext("See [the do•cs](https://example.com) for more.\n"))
}
