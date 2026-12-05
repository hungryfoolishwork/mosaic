#if os(macOS)
import Foundation
import Testing
import AppKit
import SwiftTreeSitter
import SwiftTreeSitterLayer
import TreeSitterMarkdownInline
@testable import NoahEditor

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

private let markdownLanguage = try! DocumentKind.markdown.configuration()!

private let markdownInlineLanguage = try! LanguageConfiguration(
    tree_sitter_markdown_inline(),
    name: "MarkdownInline",
    queriesURL: queriesURL(bundle: "TreeSitterMarkdown_TreeSitterMarkdownInline")
)

/// A Markdown highlighter over an offscreen text view, with a preamble measured much as a
/// note's header block is: every line down to the first blank one, when the first starts
/// `Content-Type:` and each has a colon.
@MainActor
private final class Harness {
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 2000))
    let highlighter: DocumentHighlighter

    var layoutManager: NSTextLayoutManager { textView.textLayoutManager! }
    var contentStorage: NSTextContentStorage { layoutManager.textContentManager as! NSTextContentStorage }
    var storage: NSTextStorage { contentStorage.textStorage! }

    init(_ text: String, preamble: Bool = true) {
        let configuration = LanguageLayer.Configuration(languageProvider: { name in
            name.lowercased() == "markdown_inline" ? markdownInlineLanguage : nil
        })
        let layoutManager = textView.textLayoutManager!
        highlighter = try! DocumentHighlighter(
            layoutManager: layoutManager,
            contentStorage: layoutManager.textContentManager as! NSTextContentStorage,
            theme: .defaultTheme,
            language: markdownLanguage,
            layerConfiguration: configuration
        )
        storage.delegate = highlighter
        textView.string = text
        if preamble { highlighter.setPreamble(Self.headerLength) }
        highlight()
    }

    static func headerLength(of text: String) -> Int {
        guard text.hasPrefix("Content-Type:"), let blank = text.range(of: "\n\n") else { return 0 }
        // A line with no colon in it isn't a header, and a block with one isn't a block.
        guard text[..<blank.lowerBound].split(separator: "\n").allSatisfy({ $0.contains(":") }) else { return 0 }
        return text.utf16.distance(from: text.startIndex, to: blank.upperBound)
    }

    func highlight() {
        layoutManager.textViewportLayoutController.layoutViewport()
        highlighter.highlightViewport()
    }

    func replace(_ old: String, with new: String) {
        storage.replaceCharacters(in: (storage.string as NSString).range(of: old), with: new)
        highlight()
    }

    /// The foreground color rendered at the first occurrence of `substring`.
    func color(of substring: String) -> NSColor? {
        let range = (storage.string as NSString).range(of: substring)
        let start = contentStorage.location(contentStorage.documentRange.location, offsetBy: range.location)!
        var color: NSColor?
        layoutManager.enumerateRenderingAttributes(from: start, reverse: false) { _, attributes, _ in
            color = attributes[.foregroundColor] as? NSColor
            return false
        }
        return color
    }

    func font(of substring: String) -> NSFont? {
        storage.attribute(.font, at: (storage.string as NSString).range(of: substring).location, effectiveRange: nil) as? NSFont
    }

    func isCode(before substring: String) -> Bool {
        highlighter.isCodeContext(at: (storage.string as NSString).range(of: substring).location)
    }
}

private var theme: Theme { .defaultTheme }
private let secondary = Theme.defaultTheme.secondary
private let foreground = Theme.defaultTheme.foreground
private let title = Theme.defaultTheme.style(for: "text.title.1", language: "Markdown")?.color
private let uri = Theme.defaultTheme.style(for: "text.uri", language: "MarkdownInline")?.color

// Header lines the Markdown grammars would color and embolden if they were Markdown.
private let document = """
Content-Type: text/markdown; charset=utf-8; profile=wild:bookmark
From: **Nathan** <https://example.com/key>
URL: <https://wholeearth.info>

# Tides

Low at six, see <https://tides.example>.

"""

@Test @MainActor func aPreambleIsDrawnApartAndNotAsTheLanguage() {
    let harness = Harness(document)
    for line in ["Content-Type", "From:", "**Nathan**", "Nathan", "https://example.com/key", "URL:", "https://wholeearth.info"] {
        #expect(harness.color(of: line) == secondary, "\(line)")
        #expect(harness.font(of: line) == theme.font, "\(line)")
    }
    // The document under it is highlighted as ever.
    #expect(harness.color(of: "Tides") == title)
    #expect(harness.font(of: "Tides") == theme.font(bold: true, italic: false))
    #expect(harness.color(of: "Low at six") == foreground)
    #expect(harness.color(of: "https://tides.example") == uri)
}

@Test @MainActor func withoutAPreambleTheSameLinesAreTheLanguage() {
    let harness = Harness(document, preamble: false)
    #expect(harness.color(of: "Content-Type") == foreground)
    #expect(harness.color(of: "https://wholeearth.info") == uri)
    #expect(harness.font(of: "Nathan") == theme.font(bold: true, italic: false))

    // Given one, and taken away again: the next pass draws each.
    harness.highlighter.setPreamble(Harness.headerLength)
    harness.highlight()
    #expect(harness.color(of: "https://wholeearth.info") == secondary && harness.font(of: "Nathan") == theme.font)
    harness.highlighter.setPreamble(nil)
    harness.highlight()
    #expect(harness.color(of: "https://wholeearth.info") == uri && harness.font(of: "Nathan") == theme.font(bold: true, italic: false))
}

@Test @MainActor func aPreambleIsMeasuredAgainAsItIsTyped() {
    let harness = Harness(document)
    // Its blank line deleted, there is no preamble: every line is the document's.
    harness.replace("\n\n# Tides", with: "\n# Tides")
    #expect(harness.color(of: "Content-Type") == foreground)
    #expect(harness.color(of: "https://wholeearth.info") == uri)
    // Put back, it is apart again, and a line added to it is part of it.
    harness.replace("\n# Tides", with: "\nTags: *coast*\n\n# Tides")
    #expect(harness.color(of: "Content-Type") == secondary)
    #expect(harness.color(of: "*coast*") == secondary && harness.font(of: "coast") == theme.font)
    #expect(harness.color(of: "Tides") == title)
}

@Test @MainActor func typingAssistsStayOutOfAPreamble() {
    let harness = Harness(document)
    #expect(harness.isCode(before: "Content-Type"))
    #expect(harness.isCode(before: "Nathan"))
    #expect(harness.isCode(before: "\n# Tides"))
    // At its end the caret is at the start of the document, which is prose.
    #expect(!harness.isCode(before: "# Tides"))
    #expect(!harness.isCode(before: "Low at six"))
    #expect(!Harness(document, preamble: false).isCode(before: "Nathan"))
}
#endif
