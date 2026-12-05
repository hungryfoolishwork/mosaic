import Foundation

/// The leading structure of a Markdown list/quote line: indentation,
/// the marker, and the whitespace after it — plus the marker the
/// *next* line should start with.
struct MarkdownMarker {
    let indent: String
    let spacing: String
    /// UTF-16 length of indent + marker + spacing.
    let prefixLength: Int
    /// Marker for the continuation line: bullets and quotes repeat,
    /// ordered lists increment, task checkboxes reset to unchecked.
    let next: String

    private static let pattern = try! NSRegularExpression(
        pattern: #"^([ \t]*)((?:[-*+])(?:[ \t]\[[ xX]\])?|\d{1,9}[.)]|>)([ \t]+)"#
    )

    init?(line: String) {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = Self.pattern.firstMatch(in: line, range: range) else {
            return nil
        }
        indent = ns.substring(with: match.range(at: 1))
        spacing = ns.substring(with: match.range(at: 3))
        prefixLength = match.range.length
        next = Self.continuation(of: ns.substring(with: match.range(at: 2)))
    }

    private static func continuation(of marker: String) -> String {
        if marker.hasSuffix("]") {
            // Task item: keep the bullet, reset the checkbox.
            return "\(marker.prefix(1)) [ ]"
        }
        if let delimiter = marker.last, let n = Int(marker.dropLast()) {
            return "\(n + 1)\(delimiter)"
        }
        return marker
    }
}

public struct MarkdownNewlineRule: TypingRule {

    public init() {}

    public func rewrite(_ edit: PendingEdit) -> EditRewrite? {
        // A plain return at a collapsed caret; anything else — paste,
        // selection replacement — passes through untouched.
        guard edit.replacement == "\n", edit.range.length == 0 else { return nil }

        let lineRange = edit.lineRange
        let line = edit.text.substring(with: lineRange)
        guard let marker = MarkdownMarker(line: line) else { return nil }

        // Return inside the marker itself ("-| foo") is not a
        // continuation gesture — let it split the line normally.
        let caretInLine = edit.range.location - lineRange.location
        guard caretInLine >= marker.prefixLength else { return nil }

        let content = (line as NSString)
            .substring(from: marker.prefixLength)
            .trimmingCharacters(in: .newlines)

        if content.isEmpty {
            // Return on an empty item exits the list: delete the
            // marker prefix, stay on the (now empty) line.
            return EditRewrite(
                range: NSRange(location: lineRange.location, length: caretInLine),
                text: "",
                selection: NSRange(location: lineRange.location, length: 0)
            )
        }

        let insertion = "\n" + marker.indent + marker.next + marker.spacing
        return EditRewrite(
            range: edit.range,
            text: insertion,
            selection: NSRange(
                location: edit.range.location + (insertion as NSString).length,
                length: 0
            )
        )
    }
}

extension DocumentKind {
    /// Typing rules for this kind, consulted by the platform
    /// coordinators before every edit. Stateless and allocation-free —
    /// EditorConfig is rebuilt on every SwiftUI render, so unlike the
    /// grammar (memoized, ~1.4s to compile) these are cheap enough to
    /// construct each time.
    public var typingRules: [any TypingRule] {
        switch self {
        case .markdown: [MarkdownNewlineRule()]
        default: []
        }
    }
}
