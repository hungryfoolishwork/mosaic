#if os(macOS)
import Foundation
import Testing
import AppKit
import SwiftTreeSitter
import SwiftTreeSitterLayer
import TreeSitterMarkdownInline
import TreeSitterBash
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

/// The vendored Markdown queries, which are what's under test.
private let markdownLanguage = try! DocumentKind.markdown.configuration()!

private let markdownInlineLanguage = try! LanguageConfiguration(
    tree_sitter_markdown_inline(),
    name: "MarkdownInline",
    queriesURL: queriesURL(bundle: "TreeSitterMarkdown_TreeSitterMarkdownInline")
)

private let bashLanguage = try! LanguageConfiguration(
    tree_sitter_bash(),
    name: "Bash",
    queriesURL: queriesURL(bundle: "TreeSitterBash_TreeSitterBash")
)

/// A real highlighter over an offscreen TextKit 2 text view, so tests can
/// edit through the text storage and read back the rendering attributes
/// the viewport pass applied.
@MainActor
private final class Harness {
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 2000))
    let highlighter: DocumentHighlighter

    var layoutManager: NSTextLayoutManager { textView.textLayoutManager! }
    var contentStorage: NSTextContentStorage { layoutManager.textContentManager as! NSTextContentStorage }
    var storage: NSTextStorage { contentStorage.textStorage! }

    init(_ text: String) {
        let configuration = LanguageLayer.Configuration(languageProvider: { name in
            switch name.lowercased() {
            case "markdown_inline": markdownInlineLanguage
            case "bash": bashLanguage
            default: nil
            }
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
        highlight()
    }

    func highlight() {
        layoutManager.textViewportLayoutController.layoutViewport()
        highlighter.highlightViewport()
    }

    /// Types `text` at `location` one keystroke at a time, highlighting
    /// after each as the debounced pass would.
    func type(_ text: String, at location: Int) {
        var location = location
        for character in text {
            storage.replaceCharacters(in: NSRange(location: location, length: 0), with: String(character))
            location += 1
            highlight()
        }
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
}

private let function = Theme.defaultTheme.style(for: "function", language: "Bash")?.color
private let comment = Theme.defaultTheme.style(for: "comment", language: "Bash")?.color
private let foreground = Theme.defaultTheme.foreground

private let document = """
# Workflow

```bash
# create a repo
gh repo create someapp --private
```

```bash
# remove worktree
git worktree remove ../someapp-sync
```

After the fences.

"""

/// Tokens the injected grammar doesn't name keep the foreground rather than
/// a tint from the enclosing block.
@Test @MainActor func fenceContentKeepsForeground() {
    let harness = Harness(document)
    #expect(harness.color(of: "gh") == function)
    #expect(harness.color(of: " repo create") == foreground)
    #expect(harness.color(of: "--private") == foreground)
}

/// Typing at the very start of a fence's content shifts the bash layer's old
/// range; without a rebuild the new line goes unhighlighted and every later
/// fence keeps stale colors.
@Test @MainActor func typingAtFenceStartKeepsHighlighting() {
    let harness = Harness(document)
    let start = (document as NSString).range(of: "# create a repo").location
    harness.type("echo hi\n", at: start)

    #expect(harness.color(of: "echo") == function)
    #expect(harness.color(of: "# create a repo") == comment)
    #expect(harness.color(of: "gh") == function)
    #expect(harness.color(of: "git") == function)
    #expect(harness.color(of: "# remove worktree") == comment)
}

@Test @MainActor func deletedFenceLeavesProsePlain() {
    let harness = Harness(document)
    let fence = (document as NSString).range(of: "```bash\n# remove worktree\ngit worktree remove ../someapp-sync\n```\n")
    harness.storage.replaceCharacters(in: fence, with: "")
    harness.highlight()

    #expect(harness.color(of: "After the fences.") == foreground)
    #expect(harness.color(of: "gh") == function)
}
#endif
