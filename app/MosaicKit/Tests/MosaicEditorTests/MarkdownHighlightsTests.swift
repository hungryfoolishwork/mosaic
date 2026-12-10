import Foundation
import Testing
import SwiftTreeSitter
@testable import MosaicEditor

/// Pins the vendored Markdown highlights query: headings capture per level
/// (`text.title.1` … `.6`) so themes can style each level individually.
@Suite struct MarkdownHighlightsTests {

    /// Capture names mapped to the text they cover, for `source`.
    private func captures(in source: String) throws -> [String: [String]] {
        let config = try #require(try DocumentKind.markdown.configuration())
        let query = try #require(config.queries[.highlights])

        let parser = Parser()
        try parser.setLanguage(config.language)
        let tree = try #require(parser.parse(source))
        let root = try #require(tree.rootNode)

        var found: [String: [String]] = [:]
        let cursor = query.execute(node: root, in: tree)
        while let match = cursor.next() {
            for capture in match.captures {
                guard let name = capture.name,
                      let range = Range(capture.node.range, in: source) else { continue }
                found[name, default: []].append(String(source[range]))
            }
        }
        return found
    }

    @Test func atxHeadingsCapturePerLevel() throws {
        let found = try captures(in: "# One\n\n## Two\n\n###### Six\n")
        #expect(found["text.title.1"] == ["One"])
        #expect(found["text.title.2"] == ["Two"])
        #expect(found["text.title.6"] == ["Six"])
        #expect(found["text.title"] == nil)
    }

    @Test func setextHeadingsCapturePerLevel() throws {
        let found = try captures(in: "One\n===\n\nTwo\n---\n")
        #expect(found["text.title.1"]?.first?.hasPrefix("One") == true)
        #expect(found["text.title.2"]?.first?.hasPrefix("Two") == true)
    }

    @Test func unnamedLevelsFallBackInTheme() throws {
        // The theme side of the contract: a capture the theme doesn't name
        // exactly resolves to its closest prefix entry.
        let theme = Theme(styles: ["text.title": Style(bold: true)])
        let style = try #require(theme.style(for: "text.title.3"))
        #expect(style.bold)
    }
}
