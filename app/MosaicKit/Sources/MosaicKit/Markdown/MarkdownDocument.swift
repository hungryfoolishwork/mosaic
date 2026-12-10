import Foundation

/// A Markdown file as a tree of blocks, ready to draw.
///
/// Foundation does the parsing, so this follows CommonMark with tables, strikethrough and autolinks. Foundation
/// hands back one flat run of text tagged with the blocks each piece sits in, and this type rebuilds the tree
/// from those tags.
public struct MarkdownDocument: Hashable, Sendable {
    public var blocks: [MarkdownBlock]

    public init(blocks: [MarkdownBlock] = []) {
        self.blocks = blocks
    }

    public init(_ source: String) {
        self.init(source, isMessage: false)
    }

    /// A message in a conversation, which is written a line at a time and read as it was written.
    ///
    /// A line break inside a paragraph is kept as one, where a file's joins the two lines. A tag written among
    /// the words stays, where a file's is dropped: in a message `<T>` is more often a type than HTML. And the
    /// first lines are never front matter. A message that comes to no blocks at all, such as one that is only
    /// a comment, is shown as it was written: nothing that was said goes unseen.
    public init(message: String) {
        self.init(message, isMessage: true)
        if blocks.isEmpty, !message.allSatisfy(\.isWhitespace) {
            blocks = [MarkdownBlock(id: 0, content: .paragraph(AttributedString(message)))]
        }
    }

    private init(_ source: String, isMessage: Bool) {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        )
        let markdown = isMessage ? source : Self.removingFrontMatter(from: source)
        guard let text = try? AttributedString(markdown: markdown, options: options) else {
            // Nothing Foundation could make sense of, so show the source as it is.
            blocks = [MarkdownBlock(id: 0, content: .paragraph(AttributedString(source)))]
            return
        }
        blocks = MarkdownTree(text, isMessage: isMessage).blocks
    }

    /// Parses off the main thread, for a file that may be long.
    @concurrent
    public static func parsing(_ source: String) async -> MarkdownDocument {
        MarkdownDocument(source)
    }

    /// Drops a leading block of metadata between `---` lines. It is for tools, and would otherwise be read as a
    /// rule followed by a heading.
    static func removingFrontMatter(from source: String) -> String {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return source }
        return lines[(end + 1)...].joined(separator: "\n")
    }
}

public struct MarkdownBlock: Identifiable, Hashable, Sendable {
    /// Unique within the document.
    public let id: Int
    public var content: Content

    public indirect enum Content: Hashable, Sendable {
        case heading(level: Int, text: AttributedString)
        case paragraph(AttributedString)
        /// A paragraph that holds only a picture.
        case image(source: String, description: String)
        case code(language: String?, text: String)
        case quote([MarkdownBlock])
        case list(MarkdownList)
        case table(MarkdownTable)
        case rule
        /// HTML written straight into the file. It is shown as written, not interpreted.
        case html(String)
    }
}

public struct MarkdownList: Hashable, Sendable {
    public var isOrdered: Bool
    public var items: [Item]

    public struct Item: Identifiable, Hashable, Sendable {
        public let id: Int
        /// The item's number in an ordered list.
        public var ordinal: Int
        /// Whether a task is ticked. Nil for an item that isn't a task.
        public var isChecked: Bool?
        public var blocks: [MarkdownBlock]
    }
}

public struct MarkdownTable: Hashable, Sendable {
    public enum Alignment: Hashable, Sendable {
        case leading, center, trailing
    }

    /// One per column.
    public var alignments: [Alignment]
    public var header: [AttributedString]
    public var rows: [[AttributedString]]
}

/// Rebuilds the block tree from Foundation's tagged text.
private struct MarkdownTree {

    private final class Node {
        let kind: PresentationIntent.Kind?
        let id: Int
        var children: [Node] = []
        var text = AttributedString()

        init(kind: PresentationIntent.Kind?, id: Int) {
            self.kind = kind
            self.id = id
        }
    }

    private let root = Node(kind: nil, id: 0)

    /// - Parameter isMessage: Whether the text is a message in a conversation, which keeps its line breaks and
    ///   the tags among its words.
    init(_ text: AttributedString, isMessage: Bool) {
        // Foundation numbers blocks from 1. HTML blocks have no number, so they count down from -1.
        var htmlID = 0
        for run in text.runs {
            let inline = run.inlinePresentationIntent ?? []
            guard let intent = run.presentationIntent else {
                if inline.contains(.blockHTML) {
                    htmlID -= 1
                    let node = Node(kind: nil, id: htmlID)
                    node.text = AttributedString(text[run.range])
                    root.children.append(node)
                }
                continue
            }
            // Components come innermost first. Walk them from the outside in, reusing the block still open
            // at each level.
            var node = root
            for component in intent.components.reversed() {
                if let last = node.children.last, last.id == component.identity {
                    node = last
                } else {
                    let child = Node(kind: component.kind, id: component.identity)
                    node.children.append(child)
                    node = child
                }
            }
            if isMessage, inline.contains(.softBreak) {
                // Foundation hands the end of a line back as a space. A message gets its line break back.
                node.text.append(AttributedString("\n", attributes: run.attributes))
            } else if isMessage || !inline.contains(.inlineHTML) {
                // In a file, HTML tags inside a line are dropped. What they wrap is kept.
                node.text.append(text[run.range])
            }
        }
    }

    var blocks: [MarkdownBlock] {
        root.children.compactMap(block)
    }

    private func block(_ node: Node) -> MarkdownBlock? {
        guard let kind = node.kind else {
            // HTML blocks that follow one another arrive as one. A comment among them is a note to whoever
            // edits the file, and is left out.
            let html = String(node.text.characters)
                .replacing(/<!--.*?-->/.dotMatchesNewlines(), with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !html.isEmpty else { return nil }
            return MarkdownBlock(id: node.id, content: .html(html))
        }

        let content: MarkdownBlock.Content
        switch kind {
        case .header(let level):
            content = .heading(level: level, text: node.text)
        case .paragraph:
            content = image(in: node.text) ?? .paragraph(node.text)
        case .codeBlock(let language):
            var code = String(node.text.characters)
            if code.hasSuffix("\n") { code.removeLast() }
            content = .code(language: language.flatMap { $0.isEmpty ? nil : $0 }, text: code)
        case .blockQuote:
            content = .quote(node.children.compactMap(block))
        case .orderedList, .unorderedList:
            let isOrdered = if case .orderedList = kind { true } else { false }
            content = .list(MarkdownList(isOrdered: isOrdered, items: node.children.compactMap(item)))
        case .table(let columns):
            content = .table(table(node, columns: columns))
        case .thematicBreak:
            content = .rule
        case .listItem, .tableHeaderRow, .tableRow, .tableCell:
            // Only found inside a list or table, which read them themselves.
            return nil
        @unknown default:
            content = .paragraph(node.text)
        }
        return MarkdownBlock(id: node.id, content: content)
    }

    /// A paragraph that is one picture and nothing else is shown as the picture.
    private func image(in text: AttributedString) -> MarkdownBlock.Content? {
        var found: (source: String, description: String)?
        for run in text.runs {
            let piece = String(text[run.range].characters)
            if let url = run.imageURL {
                guard found == nil else { return nil }
                found = (url.relativeString, piece)
            } else if !piece.allSatisfy(\.isWhitespace) {
                return nil
            }
        }
        return found.map { .image(source: $0.source, description: $0.description) }
    }

    private func item(_ node: Node) -> MarkdownList.Item? {
        guard case .listItem(let ordinal) = node.kind else { return nil }
        var blocks = node.children.compactMap(block)
        var isChecked: Bool?
        // Foundation leaves a task's box in the text. Take it out and remember what it said.
        if let first = blocks.first, case .paragraph(var text) = first.content {
            let start = String(text.characters.prefix(4))
            if ["[ ] ", "[x] ", "[X] "].contains(start) {
                isChecked = start != "[ ] "
                text.removeSubrange(text.startIndex..<text.index(text.startIndex, offsetByCharacters: 4))
                blocks[0].content = .paragraph(text)
            }
        }
        return MarkdownList.Item(id: node.id, ordinal: ordinal, isChecked: isChecked, blocks: blocks)
    }

    private func table(_ node: Node, columns: [PresentationIntent.TableColumn]) -> MarkdownTable {
        let alignments = columns.map { column -> MarkdownTable.Alignment in
            switch column.alignment {
            case .center: .center
            case .right: .trailing
            default: .leading
            }
        }
        // A cell with nothing in it has no text to tag, so it is missing. Rows are filled out by column number.
        func cells(_ row: Node) -> [AttributedString] {
            var cells = Array(repeating: AttributedString(), count: columns.count)
            for cell in row.children {
                if case .tableCell(let column) = cell.kind, cells.indices.contains(column) {
                    cells[column] = cell.text
                }
            }
            return cells
        }
        var table = MarkdownTable(alignments: alignments, header: cells(Node(kind: nil, id: 0)), rows: [])
        for row in node.children {
            switch row.kind {
            case .tableHeaderRow: table.header = cells(row)
            case .tableRow: table.rows.append(cells(row))
            default: break
            }
        }
        return table
    }
}
