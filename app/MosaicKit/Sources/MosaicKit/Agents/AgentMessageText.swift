import SwiftUI
import MosaicProtocol

/// What a message says, as it is drawn inside its bubble.
///
/// The owner's is one run of text, kept as it was typed. An agent's is Markdown, and is drawn as the blocks it
/// was written in: paragraphs, lists, tables, code, quotes and headings. A selection stays within one block.
struct MessageText: View {
    let message: ChatMessage
    let documents: MessageDocuments

    /// The size of an agent's words, which follows the size of text chosen for the device as `Font.body` does.
    @ScaledMetric(relativeTo: .body) private var textSize = AgentChatView.Metrics.textSize

    var body: some View {
        if message.author == .user {
            Text(Self.inline(message.text))
                .font(.body)
                .foregroundStyle(Color.white)
                .tint(Color.white)
        } else {
            MarkdownBlocks(blocks: documents.document(for: message).blocks, style: .chat(textSize: textSize))
                .tint(Color.agentAccent)
        }
    }

    /// The owner's words, with Markdown as far as it goes within a line: emphasis, code and links. Nothing
    /// they typed is taken for a heading or a list, and their line breaks stay where they put them.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// An agent's messages as blocks, each read once however often its bubble scrolls in and out of view.
///
/// A message is read when it is first drawn, there and then. A reply is short, so reading it takes far less
/// time than drawing it, and its bubble has its full height from the start: nothing moves once it is shown.
@MainActor
final class MessageDocuments {
    private var documents: [String: (text: String, document: MarkdownDocument)] = [:]

    /// The blocks of a message, read again only if what it says has changed.
    func document(for message: ChatMessage) -> MarkdownDocument {
        if let kept = documents[message.id], kept.text == message.text {
            return kept.document
        }
        let document = MarkdownDocument(message: message.text)
        documents[message.id] = (message.text, document)
        return document
    }
}

extension MarkdownTheme {

    /// How an agent's message looks in its bubble. The reading themes are for a page. This one is for a few
    /// lines among others: text the size a bubble's has always been, headings that are little more than bold,
    /// and blocks that sit close together.
    ///
    /// It isn't one of `all`, so it is never offered as a way to read a file.
    static func chat(textSize: CGFloat) -> MarkdownTheme {
        #if os(iOS)
        // The system sets its body text on lines a little further apart than the typeface asks for. A font
        // made from a size doesn't know that, so the difference is put back between the lines.
        let lineSpacing = textSize * 0.1
        #else
        let lineSpacing: CGFloat = 0
        #endif
        return MarkdownTheme(
            id: "chat", name: "Chat",
            design: .default, headingDesign: .default, bodySize: textSize, lineSpacing: lineSpacing, measure: .infinity,
            headingScale: [1.15, 1.08, 1, 1, 1, 1], headingWeight: .bold,
            rulesHeadings: false, italicizesQuotes: false,
            link: .agentAccent, underlinesLinks: false,
            blockSpacing: 0.6
        )
    }
}

extension MarkdownStyle {

    /// Where an agent's message is drawn: a bubble that is no wider than what it says. Links lead where they
    /// say, as they always have in a conversation. A picture is named and never loaded: a message comes from
    /// a session, and drawing it must not reach out to the network or to a file.
    static func chat(textSize: CGFloat) -> MarkdownStyle {
        MarkdownStyle(
            theme: .chat(textSize: textSize), color: Color.primary.opacity(AgentChatView.Metrics.textOpacity),
            fitsContent: true, link: { $0 }, image: { _ in nil }
        )
    }
}
