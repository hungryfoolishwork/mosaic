import Foundation

/// An edit the text view is about to perform, as reported by
/// `shouldChangeTextIn`: the document as it stands, the range being
/// replaced (the caret, when just typing), and the incoming text
/// ("\n" for return).
public struct PendingEdit {
    public let text: NSString
    public let range: NSRange
    public let replacement: String

    public init(text: NSString, range: NSRange, replacement: String) {
        self.text = text
        self.range = range
        self.replacement = replacement
    }

    /// The full line range containing the caret, including any
    /// trailing newline.
    public var lineRange: NSRange {
        text.lineRange(for: NSRange(location: range.location, length: 0))
    }
}

/// What a rule wants the text view to do instead of the pending edit.
public struct EditRewrite: Equatable {
    public let range: NSRange
    public let text: String
    /// Caret after the rewrite, in post-edit coordinates.
    public let selection: NSRange

    public init(range: NSRange, text: String, selection: NSRange) {
        self.range = range
        self.text = text
        self.selection = selection
    }
}

/// One typing convenience. Rules are pure: same edit in, same answer
/// out, no side effects — that's what makes the behavior matrix
/// testable without a text view. Return nil to let the edit proceed.
public protocol TypingRule: Sendable {
    func rewrite(_ edit: PendingEdit) -> EditRewrite?
}

extension Array where Element == any TypingRule {
    /// First rule that claims the edit wins.
    func rewrite(for edit: PendingEdit) -> EditRewrite? {
        for rule in self {
            if let rewrite = rule.rewrite(edit) { return rewrite }
        }
        return nil
    }
}
