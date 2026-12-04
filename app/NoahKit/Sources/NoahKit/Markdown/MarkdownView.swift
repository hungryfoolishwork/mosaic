import ImageIO
import SwiftUI

/// A Markdown file laid out for reading: a column of text no wider than the theme's measure, centered in the
/// space it is given.
///
/// Text can be selected a block at a time. Blocks are separate views, so a selection can't run from one into
/// the next.
struct MarkdownView: View {
    let document: MarkdownDocument
    let theme: MarkdownTheme
    /// The space around the column of text.
    var inset: CGFloat = 32
    /// Where a link written in the file leads, or nil for one that leads nowhere.
    var link: (URL) -> URL? = { $0 }
    /// The file on disk for a picture's source as written, or nil for a picture that isn't in a local file.
    var image: (String) -> URL? = { _ in nil }
    /// Called when a link is clicked. Return false to leave the link to the system.
    var open: (URL) -> Bool = { _ in false }

    var body: some View {
        ScrollView {
            MarkdownBlocks(
                blocks: document.blocks, style: MarkdownStyle(theme: theme, link: link, image: image), isLazy: true
            )
            .frame(maxWidth: theme.measure, alignment: .leading)
            .padding(inset)
            .frame(maxWidth: .infinity)
            .textSelection(.enabled)
        }
        .environment(\.openURL, OpenURLAction { open($0) ? .handled : .systemAction })
    }
}

/// What a block needs to know about where it is being drawn.
struct MarkdownStyle {
    var theme: MarkdownTheme
    var color: Color = .primary
    var isItalic = false
    /// How many lists deep the block is.
    var listDepth = 0
    var link: (URL) -> URL?
    var image: (String) -> URL?

    func text(_ text: AttributedString, size: CGFloat? = nil, weight: Font.Weight = .regular, design: Font.Design? = nil) -> AttributedString {
        theme.styled(
            text, size: size ?? theme.bodySize, weight: weight, design: design, isItalic: isItalic, color: color, link: link
        )
    }
}

/// A run of blocks, one under the other, with the space between them set by what they are.
struct MarkdownBlocks: View {
    let blocks: [MarkdownBlock]
    let style: MarkdownStyle
    /// The top level of a file builds its blocks as they scroll into view.
    var isLazy = false
    /// Inside a list item, blocks sit closer together.
    var isTight = false

    var body: some View {
        if isLazy {
            LazyVStack(alignment: .leading, spacing: 0) { rows }
        } else {
            VStack(alignment: .leading, spacing: 0) { rows }
        }
    }

    private var rows: some View {
        ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
            MarkdownBlockView(block: block, style: style)
                .padding(.top, index == 0 ? 0 : spacing(before: block, after: blocks[index - 1]))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A heading sits well clear of what came before and close to what it introduces.
    private func spacing(before block: MarkdownBlock, after previous: MarkdownBlock) -> CGFloat {
        let theme = style.theme
        if case .heading(let level, _) = block.content {
            return theme.em(level <= 2 ? 2 : 1.6)
        }
        if case .heading(let level, _) = previous.content {
            // A title gets a little more room under it than a section heading.
            return theme.em(level == 1 ? 1 : 0.7)
        }
        return theme.em(isTight ? 0.4 : 0.95)
    }
}

struct MarkdownBlockView: View {
    let block: MarkdownBlock
    let style: MarkdownStyle

    private var theme: MarkdownTheme { style.theme }

    var body: some View {
        switch block.content {
        case .heading(let level, let text):
            heading(level, text)
        case .paragraph(let text):
            Text(style.text(text))
                .lineSpacing(theme.lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
        case .image(let source, let description):
            MarkdownImage(source: source, description: description, url: style.image(source), style: style)
        case .code(_, let text):
            code(text, color: style.color)
        case .html(let text):
            code(text, color: .secondary)
        case .quote(let blocks):
            quote(blocks)
        case .list(let list):
            MarkdownListView(list: list, style: style)
        case .table(let table):
            MarkdownTableView(table: table, style: style)
        case .rule:
            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(height: 1)
                .padding(.vertical, theme.em(0.5))
        }
    }

    private func heading(_ level: Int, _ text: AttributedString) -> some View {
        let size = theme.headingSize(level)
        // The smallest headings are no bigger than the text, so they are set apart by tone instead.
        var style = style
        if level >= 5 { style.color = .secondary }
        style.isItalic = false

        return VStack(alignment: .leading, spacing: theme.em(0.4)) {
            Text(style.text(text, size: size, weight: theme.headingWeight, design: theme.headingDesign))
                .lineSpacing(theme.lineSpacing * 0.5)
                .fixedSize(horizontal: false, vertical: true)
            if theme.rulesHeadings, level <= 2 {
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: 1)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }

    /// Code keeps its line breaks, and scrolls sideways when a line is longer than the column.
    private func code(_ text: String, color: Color) -> some View {
        ScrollView(.horizontal) {
            Text(text)
                .font(.system(size: (theme.bodySize * 0.85).rounded(), design: .monospaced))
                .foregroundStyle(color)
                .lineSpacing(4)
                .fixedSize()
                .padding(.horizontal, theme.em(0.9))
                .padding(.vertical, theme.em(0.75))
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private func quote(_ blocks: [MarkdownBlock]) -> some View {
        var style = style
        style.color = .secondary
        style.isItalic = theme.italicizesQuotes

        return MarkdownBlocks(blocks: blocks, style: style)
            .padding(.leading, theme.em(1))
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary.opacity(0.18))
                    .frame(width: 3)
            }
    }
}

// MARK: Lists

private struct MarkdownListView: View {
    let list: MarkdownList
    let style: MarkdownStyle

    var body: some View {
        let theme = style.theme
        var inner = style
        inner.listDepth += 1

        return VStack(alignment: .leading, spacing: theme.em(0.4)) {
            ForEach(list.items) { item in
                // The marker lines up with the first line of the item's text.
                HStack(alignment: .firstTextBaseline, spacing: theme.em(0.5)) {
                    marker(for: item)
                        .fixedSize()
                        .frame(minWidth: markerWidth, alignment: .trailing)
                    MarkdownBlocks(blocks: item.blocks, style: inner, isTight: true)
                }
            }
        }
    }

    /// Wide enough for the longest number in an ordered list, so every item's text starts at the same place.
    private var markerWidth: CGFloat {
        let theme = style.theme
        guard list.isOrdered else { return theme.em(1.1) }
        let digits = String(list.items.map(\.ordinal).max() ?? 1).count
        // In a fixed-width face the full stop is as wide as a digit.
        return theme.em(0.62 * CGFloat(digits) + (theme.design == .monospaced ? 0.65 : 0.5))
    }

    @ViewBuilder
    private func marker(for item: MarkdownList.Item) -> some View {
        let theme = style.theme
        if let isChecked = item.isChecked {
            Text(Image(systemName: isChecked ? "checkmark.square.fill" : "square"))
                .font(.system(size: theme.bodySize * 0.95))
                .foregroundStyle(isChecked ? AnyShapeStyle(theme.link) : AnyShapeStyle(.secondary))
                .accessibilityLabel(isChecked ? "Done" : "To do")
        } else if list.isOrdered {
            Text("\(item.ordinal).")
                .font(.system(size: theme.bodySize, design: theme.design).monospacedDigit())
                .foregroundStyle(.secondary)
        } else {
            // Each level of nesting gets its own bullet.
            Text(["•", "◦", "▪"][min(style.listDepth, 2)])
                .font(.system(size: theme.bodySize, design: theme.design))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Tables

/// A table as wide as its contents, up to the width of the column of text. Past that, cells wrap.
private struct MarkdownTableView: View {
    let table: MarkdownTable
    let style: MarkdownStyle

    var body: some View {
        let theme = style.theme
        let line = Color.primary.opacity(0.14)

        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow(alignment: .firstTextBaseline) {
                ForEach(Array(table.header.enumerated()), id: \.offset) { column, text in
                    cell(text, column: column, weight: .semibold)
                }
            }
            ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                Rectangle()
                    .fill(index == 0 ? Color.primary.opacity(0.3) : line)
                    .frame(height: 1)
                    .gridCellUnsizedAxes(.horizontal)
                GridRow(alignment: .firstTextBaseline) {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, text in
                        cell(text, column: column, weight: .regular)
                    }
                }
            }
        }
        .padding(.vertical, theme.em(0.15))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(line) }
    }

    private func cell(_ text: AttributedString, column: Int, weight: Font.Weight) -> some View {
        let theme = style.theme
        let alignment = table.alignments.indices.contains(column) ? table.alignments[column] : .leading
        let horizontal: HorizontalAlignment = switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
        let textAlignment: TextAlignment = switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
        return Text(style.text(text, size: (theme.bodySize * 0.92).rounded(), weight: weight))
            .lineSpacing(theme.lineSpacing * 0.5)
            .multilineTextAlignment(textAlignment)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, theme.em(0.8))
            .padding(.vertical, theme.em(0.45))
            .gridColumnAlignment(horizontal)
    }
}

// MARK: Pictures

/// A picture from a file beside the Markdown file, at one point to the pixel as a browser would show it, and
/// scaled down when it is wider than the text. A picture that isn't in a local file is named, not fetched, so
/// opening a file never reaches out to the network.
private struct MarkdownImage: View {
    let source: String
    let description: String
    let url: URL?
    let style: MarkdownStyle

    @State private var image: LoadedImage?
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if let image {
                Image(decorative: image.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: CGFloat(image.image.width))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel(description)
            } else if url == nil || hasLoaded {
                placeholder
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .task(id: url) {
            guard let url else { return }
            image = await Self.load(url)
            hasLoaded = true
        }
    }

    /// Stands in for a picture that isn't shown. A picture on the web links to where it is.
    @ViewBuilder
    private var placeholder: some View {
        let theme = style.theme
        let label = Label(description.isEmpty ? source : description, systemImage: "photo")
            .font(.system(size: (theme.bodySize * 0.92).rounded(), design: theme.design))
        if let remote = URL(string: source), let scheme = remote.scheme, ["http", "https"].contains(scheme.lowercased()) {
            Link(destination: remote) { label }
                .foregroundStyle(theme.link)
        } else {
            label.foregroundStyle(.secondary)
        }
    }

    private struct LoadedImage: @unchecked Sendable {
        let image: CGImage
    }

    /// Reads a picture at no more than `limit` pixels on its longer side, so a huge one doesn't fill memory.
    @concurrent
    private static func load(_ url: URL, limit: Int = 2400) async -> LoadedImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return LoadedImage(image: image)
    }
}
