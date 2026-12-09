import SwiftUI

/// How a rendered Markdown file looks: its typefaces, sizes, spacing and accents.
///
/// A theme sets type and rhythm and leaves the page color to the pane, so every theme follows light and dark
/// appearance. Sizes other than `bodySize` are multiples of it.
public struct MarkdownTheme: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String

    /// The typeface for running text, and for headings when they differ.
    public var design: Font.Design
    public var headingDesign: Font.Design
    public var bodySize: CGFloat
    /// Extra space between the lines of a paragraph.
    public var lineSpacing: CGFloat
    /// The widest a line of text gets. A wide pane centers the text in a column this wide.
    public var measure: CGFloat

    /// Heading sizes for levels one to six.
    public var headingScale: [CGFloat]
    public var headingWeight: Font.Weight
    /// Draws a line under first and second level headings.
    public var rulesHeadings: Bool
    /// Sets quotations in italics.
    public var italicizesQuotes: Bool

    public var link: Color
    public var underlinesLinks: Bool

    /// How much of a page's space is left between one block and the next. A page has all of it. A message in
    /// a conversation keeps its blocks closer together.
    public var blockSpacing: CGFloat = 1

    public func headingSize(_ level: Int) -> CGFloat {
        bodySize * headingScale[min(max(level, 1), headingScale.count) - 1]
    }

    /// A multiple of the body size, for spacing that should grow with the text.
    public func em(_ multiple: CGFloat) -> CGFloat {
        (bodySize * multiple).rounded()
    }

    /// The theme with its body text `points` larger. Everything sized from the body grows with it.
    public func enlarged(by points: CGFloat) -> MarkdownTheme {
        var theme = self
        theme.bodySize += points
        return theme
    }
}

extension MarkdownTheme {

    /// The system typeface, set plainly.
    public static let modern = MarkdownTheme(
        id: "modern", name: "Modern",
        design: .default, headingDesign: .default, bodySize: 14, lineSpacing: 6, measure: 680,
        headingScale: [1.9, 1.5, 1.25, 1.1, 1, 0.9], headingWeight: .bold,
        rulesHeadings: false, italicizesQuotes: false,
        link: .accentColor, underlinesLinks: false
    )

    /// A serif at a larger size with more room between lines, for long reading.
    public static let book = MarkdownTheme(
        id: "book", name: "Book",
        design: .serif, headingDesign: .serif, bodySize: 18, lineSpacing: 8, measure: 640,
        headingScale: [2, 1.5, 1.22, 1.08, 1, 0.9], headingWeight: .semibold,
        rulesHeadings: true, italicizesQuotes: true,
        link: Color(red: 0.72, green: 0.3, blue: 0.2), underlinesLinks: false
    )

    /// Fixed-width throughout, like a draft.
    public static let typewriter = MarkdownTheme(
        id: "typewriter", name: "Typewriter",
        design: .monospaced, headingDesign: .monospaced, bodySize: 14, lineSpacing: 7, measure: 700,
        headingScale: [1.45, 1.2, 1.05, 1, 1, 1], headingWeight: .bold,
        rulesHeadings: false, italicizesQuotes: false,
        link: .primary, underlinesLinks: true
    )

    public static let all = [modern, book, typewriter]

    public static func named(_ id: String?) -> MarkdownTheme {
        all.first { $0.id == id } ?? .modern
    }
}

// MARK: Inline text

extension MarkdownTheme {

    /// Turns parsed text into text SwiftUI draws in this theme: emphasis, code, strikethrough and links.
    ///
    /// - Parameters:
    ///   - color: The color of ordinary text. Links keep the theme's.
    ///   - link: Where a link in the file should lead, or nil for a link that leads nowhere.
    func styled(
        _ text: AttributedString, size: CGFloat, weight: Font.Weight = .regular, design: Font.Design? = nil,
        isItalic: Bool = false, color: Color = .primary, link: (URL) -> URL?
    ) -> AttributedString {
        var result = AttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            var piece = AttributedString(String(text[run.range].characters))

            var font: Font
            if intent.contains(.code) {
                // A fixed-width face runs wide, so it is set a little smaller to sit level with the text.
                let scale: CGFloat = self.design == .monospaced ? 1 : 0.9
                font = .system(size: size * scale, weight: weight, design: .monospaced)
                piece.backgroundColor = Color.primary.opacity(0.07)
            } else {
                let isStrong = intent.contains(.stronglyEmphasized)
                font = .system(size: size, weight: isStrong ? Self.stronger(than: weight) : weight, design: design ?? self.design)
            }
            if intent.contains(.emphasized) != isItalic {
                font = font.italic()
            }
            piece.font = font
            piece.foregroundColor = color
            if intent.contains(.strikethrough) {
                piece.strikethroughStyle = .single
                piece.foregroundColor = color.opacity(0.6)
            }

            // A picture among words can't be drawn in line, so its description links to it instead.
            if let target = (run.link ?? run.imageURL).flatMap(link) {
                piece.link = target
                piece.foregroundColor = self.link
                if underlinesLinks {
                    piece.underlineStyle = .single
                }
            }
            result.append(piece)
        }
        return result
    }

    private static func stronger(than weight: Font.Weight) -> Font.Weight {
        switch weight {
        case .bold, .heavy, .black: .heavy
        case .semibold: .bold
        default: .bold
        }
    }
}
