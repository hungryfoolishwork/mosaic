import Foundation
import NoahProtocol
import SwiftUI
import Testing

@testable import NoahKit

/// The text of a block of running text, without its styling.
private func plain(_ text: AttributedString) -> String {
    String(text.characters)
}

private extension MarkdownBlock {
    var paragraph: String? {
        if case .paragraph(let text) = content { plain(text) } else { nil }
    }
}

/// How a message's words are read before they are drawn in its bubble.
@MainActor
@Suite struct AgentMessageTests {

    @Test func anAgentsTableIsATable() throws {
        let document = MarkdownDocument(message: """
        Here is where things stand:

        | File | Lines | State |
        |:-----|------:|:-----:|
        | `Chat.swift` | 120 | **done** |
        | `View.swift` | 48 | |

        That is all of them.
        """)
        #expect(document.blocks.count == 3)
        #expect(document.blocks[0].paragraph == "Here is where things stand:")
        guard case .table(let table) = document.blocks[1].content else {
            Issue.record("Expected a table second")
            return
        }
        #expect(table.alignments == [.leading, .trailing, .center])
        #expect(table.header.map(plain) == ["File", "Lines", "State"])
        #expect(table.rows.map { $0.map(plain) } == [["Chat.swift", "120", "done"], ["View.swift", "48", ""]])
        #expect(document.blocks[2].paragraph == "That is all of them.")
    }

    @Test func anAgentsReplyIsReadAsTheBlocksItWasWrittenIn() {
        let document = MarkdownDocument(message: """
        ## Summary

        1. First
        2. Second

        - [x] Done
        - [ ] Not yet

        ```sh
        make test
        ```

        > Quoted

        ---
        """)
        let kinds = document.blocks.map { block -> String in
            switch block.content {
            case .heading(let level, _): "heading \(level)"
            case .paragraph: "paragraph"
            case .image: "image"
            case .code(let language, let text): "code \(language ?? "") \(text)"
            case .quote: "quote"
            case .list(let list): list.isOrdered ? "ordered" : "tasks \(list.items.map(\.isChecked))"
            case .table: "table"
            case .rule: "rule"
            case .html: "html"
            }
        }
        #expect(kinds == [
            "heading 2", "ordered", "tasks [Optional(true), Optional(false)]", "code sh make test", "quote", "rule",
        ])
    }

    @Test func aLineBreakInAMessageIsKept() {
        let source = """
        Built and tested.
        Nothing else changed.

        - one line
          and the next
        """
        let message = MarkdownDocument(message: source)
        #expect(message.blocks.first?.paragraph == "Built and tested.\nNothing else changed.")
        guard case .list(let list) = message.blocks.last?.content else {
            Issue.record("Expected a list last")
            return
        }
        #expect(list.items.first?.blocks.first?.paragraph == "one line\nand the next")

        // A file still joins its lines, as Markdown says to.
        #expect(MarkdownDocument(source).blocks.first?.paragraph == "Built and tested. Nothing else changed.")
    }

    @Test func aBreakWrittenTheMarkdownWayIsOneBreakNotTwo() {
        #expect(MarkdownDocument(message: "one  \ntwo\\\nthree").blocks.first?.paragraph == "one\ntwo\nthree")
    }

    @Test func aLineBreakKeepsTheStyleItIsWrittenIn() {
        let document = MarkdownDocument(message: "**strong\nstill strong** and plain")
        guard case .paragraph(let text) = document.blocks.first?.content else {
            Issue.record("Expected a paragraph")
            return
        }
        #expect(plain(text) == "strong\nstill strong and plain")
        let strong = text.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        #expect(strong.map { plain(AttributedString(text[$0.range])) }.joined() == "strong\nstill strong")
    }

    @Test func aMessageKeepsTheTagsAmongItsWordsAndItsFirstLines() {
        // In a file the tag is dropped and what it wraps is kept.
        #expect(MarkdownDocument("An Array<Int> of them").blocks.first?.paragraph == "An Array of them")
        #expect(MarkdownDocument(message: "An Array<Int> of them").blocks.first?.paragraph == "An Array<Int> of them")

        // What a file would take for front matter is, in a message, a rule and what follows it.
        let source = "---\ntitle: Notes\n---\n\nBody"
        #expect(MarkdownDocument(source).blocks.map(\.paragraph) == ["Body"])
        #expect(MarkdownDocument(message: source).blocks.count > 1)
    }

    @Test func anHTMLBlockInAMessageIsShownAsWritten() {
        let document = MarkdownDocument(message: "Before\n\n<details>\n<summary>More</summary>\n</details>\n\nAfter")
        guard case .html(let html) = document.blocks[1].content else {
            Issue.record("Expected HTML second")
            return
        }
        #expect(html == "<details>\n<summary>More</summary>\n</details>")
    }

    @Test func aMessageThatComesToNoBlocksIsShownAsWritten() {
        #expect(MarkdownDocument(message: "<!-- a note -->").blocks.map(\.paragraph) == ["<!-- a note -->"])
        #expect(MarkdownDocument(message: "[docs]: https://example.com").blocks.map(\.paragraph) == ["[docs]: https://example.com"])
        #expect(MarkdownDocument(message: " \n").blocks.isEmpty)
    }

    @Test func whatTheOwnerTypedIsLeftAsItWas() {
        let typed = "# not a heading\n- not a list\n1. nor this\n\n\n| nor | a table |\n> or a quote\n    indented"
        #expect(plain(MessageText.inline(typed)) == typed)
        // Emphasis within a line is still drawn, as it always was.
        let styled = MessageText.inline("so *very* good\nyes")
        #expect(plain(styled) == "so very good\nyes")
        #expect(styled.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
    }

    @Test func aPictureInAMessageLoadsNothing() {
        // On a line of its own a picture is a block, which is drawn from a file only when the style names one.
        let document = MarkdownDocument(message: "Look:\n\n![A chart](https://example.com/chart.png)\n\n![Local](shot.png)")
        let sources = document.blocks.compactMap { block -> String? in
            if case .image(let source, _) = block.content { source } else { nil }
        }
        #expect(sources == ["https://example.com/chart.png", "shot.png"])
        let style = MarkdownStyle.chat(textSize: 13)
        for source in sources + ["/etc/hosts", "file:///etc/hosts", "../shot.png"] {
            #expect(style.image(source) == nil, "\(source)")
        }

        // Among words it is its description, as a link to where the picture is.
        guard case .paragraph(let text) = MarkdownDocument(message: "See ![the chart](https://example.com/c.png).").blocks.first?.content
        else {
            Issue.record("Expected a paragraph")
            return
        }
        let styled = style.text(text)
        #expect(plain(styled) == "See the chart.")
        #expect(styled.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.com/c.png"])
    }

    @Test func linksInAMessageLeadWhereTheySay() {
        guard case .paragraph(let text) = MarkdownDocument(message: "Read [the docs](https://example.com/docs).").blocks.first?.content
        else {
            Issue.record("Expected a paragraph")
            return
        }
        let styled = MarkdownStyle.chat(textSize: 13).text(text)
        #expect(styled.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.com/docs"])
    }

    @Test func aMessageIsReadOnceUntilItChanges() {
        let documents = MessageDocuments()
        var message = ChatMessage(id: "1", author: .agent, text: "One\ntwo")
        let first = documents.document(for: message)
        #expect(first.blocks.first?.paragraph == "One\ntwo")
        #expect(documents.document(for: message) == first)

        // The host sends a newer version of a message under the same ID.
        message.text = "- changed"
        guard case .list = documents.document(for: message).blocks.first?.content else {
            Issue.record("Expected the changed message to be read again")
            return
        }
    }

    @Test func theChatsThemeKeepsHeadingsCloseToTheText() {
        let theme = MarkdownTheme.chat(textSize: 13)
        let sizes = (1...6).map(theme.headingSize)
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(sizes[0] <= 13 * 1.2)
        #expect(theme.bodySize == 13)
        // It is the chat's alone, and isn't offered for reading a file.
        #expect(!MarkdownTheme.all.contains { $0.id == theme.id })
    }
}
