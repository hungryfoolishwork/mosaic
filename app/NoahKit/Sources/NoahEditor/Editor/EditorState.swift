import Foundation
import Observation
import SwiftTreeSitter

/// The editor's external surface for one document: live read-models the editor
/// pushes out (stats, outline) plus commands you send in (find, reveal, taking
/// the keyboard and giving it up).
///
/// Create one with `@State`, hand it to `Editor`, then read its properties in a
/// SwiftUI `body` (Observation re-renders the views that read a changed one) and
/// call its commands.
///
/// ```swift
/// @State private var editor = EditorState()
/// ...
/// Editor(text: $document.text, config: config, state: editor)
/// Text("Ln \(editor.stats.cursorLine), Col \(editor.stats.cursorColumn)")
/// ```
@Observable
@MainActor
public final class EditorState {

    /// Live metrics about the document and caret.
    public struct Stats: Sendable, Equatable {
        /// Number of characters (grapheme clusters), matching what a user perceives.
        public var characterCount = 0
        /// Number of whitespace-separated words.
        public var wordCount = 0
        /// Number of lines (newline-delimited; an empty document is 1 line).
        public var lineCount = 1
        /// 1-based line of the caret (the start of the selection).
        public var cursorLine = 1
        /// 1-based column of the caret, counted in UTF-16 units.
        public var cursorColumn = 1
        /// Number of characters currently selected (0 when it's just a caret).
        public var selectionLength = 0

        public init() {}

        /// Computes metrics from the document text and the current selection.
        /// `selectedRange` is the text view's UTF-16 `NSRange`.
        init(text: String, selectedRange: NSRange) {
            var characters = 0
            var words = 0
            var lines = 1
            var inWord = false
            for character in text {
                characters += 1
                if character == "\n" { lines += 1 }
                if character.isWhitespace {
                    inWord = false
                } else if !inWord {
                    inWord = true
                    words += 1
                }
            }
            characterCount = characters
            wordCount = words
            lineCount = lines
            selectionLength = selectedRange.length
            (cursorLine, cursorColumn) = Self.lineColumn(in: text, utf16Offset: selectedRange.location)
        }

        /// Resolves a UTF-16 offset to a 1-based line and column.
        private static func lineColumn(in text: String, utf16Offset: Int) -> (line: Int, column: Int) {
            let clamped = max(0, min(utf16Offset, text.utf16.count))
            let end = text.utf16.index(text.utf16.startIndex, offsetBy: clamped)
            var line = 1
            var column = 1
            for unit in text.utf16[..<end] {
                if unit == 0x0A {
                    line += 1
                    column = 1
                } else {
                    column += 1
                }
            }
            return (line, column)
        }
    }

    /// Live metrics, updated as the user types and moves the caret.
    public private(set) var stats = Stats()

    /// Document symbols/headings, updated (debounced) as the document changes.
    public private(set) var outline: [OutlineItem] = []

    public init() {}

    /// Presents the system find UI (the find bar on macOS, the find navigator
    /// on iOS). No-op until the editor's view exists.
    public func presentFind() {
        presentFindHandler?()
    }

    /// Puts the caret at the start of `range` and scrolls it into view: the
    /// jump an outline row makes, given its `OutlineItem.range`. The editor
    /// takes the keyboard's attention, so typing goes on from there. No-op
    /// until the editor's view exists, and while the editor is covered.
    public func reveal(_ range: NSRange) {
        revealHandler?(range)
    }

    /// Takes the keyboard's attention, with no click in the text: the caret
    /// shows where it was last, and typing goes on from there. For a host
    /// with its own idea of what is in front, such as a pane that has become
    /// the one in use. No-op until the editor's view is in a window, while
    /// the editor is covered, and when the editor or its find bar has the
    /// keyboard already.
    ///
    /// On the Mac nothing scrolls, and text that hasn't been clicked in has
    /// the caret at its start. A key pressed before the keyboard is taken
    /// types nothing. One that is still down has its repeats dropped until a
    /// key is pressed afresh, so the Return that opened a file adds no lines
    /// to it however long it is held. One that only arrives afterwards,
    /// because the app was busy, is dropped too.
    ///
    /// On iOS this brings up the keyboard, and text that hasn't been tapped
    /// has the caret at its end.
    public func takeFocus() {
        takeFocusHandler?()
    }

    /// Gives up the keyboard's attention when the editor, or its find bar, has
    /// it: the caret goes, and typing no longer reaches the text. For a host
    /// with its own idea of what is in front, such as a pane that has stopped
    /// being the one in use. No-op until the editor's view exists.
    public func resignFocus() {
        resignFocusHandler?()
    }

    // MARK: - Editor-facing surface

    /// Installed by the editor view; backs `presentFind()`.
    var presentFindHandler: (() -> Void)?

    /// Installed by the editor view; backs `reveal(_:)`.
    var revealHandler: ((NSRange) -> Void)?

    /// Installed by the editor view; backs `takeFocus()`.
    var takeFocusHandler: (() -> Void)?

    /// Installed by the editor view; backs `resignFocus()`.
    var resignFocusHandler: (() -> Void)?

    private var statsTask: Task<Void, Never>?

    /// Recomputes stats, coalescing rapid edits and doing the O(n) scan off the
    /// main thread — a full-document scan per keystroke would stall typing in a
    /// large document. Stats are display-only, so a small lag is fine.
    func setNeedsStats(text: String, selectedRange: NSRange) {
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            if Task.isCancelled { return }
            let computed = await Task.detached(priority: .utility) {
                Stats(text: text, selectedRange: selectedRange)
            }.value
            if Task.isCancelled { return }
            self?.stats = computed
        }
    }

    func updateOutline(_ items: [OutlineItem]) {
        outline = items
    }
}

/// A single symbol/heading in the document outline.
public struct OutlineItem: Identifiable, Hashable, Sendable {
    /// The symbol name (function name, type name, heading text, …).
    public let name: String
    /// The kind of symbol, e.g. "struct", "class", "function", "method",
    /// "property", "protocol", "enum", "heading".
    public let kind: String
    /// 1-based nesting depth. Headings use their markdown level (h1 == 1); code
    /// symbols use the count of enclosing scopes + 1 (a top-level type is 1, its
    /// members are 2, …).
    public let level: Int
    /// The range of the symbol name in the document (UTF-16) — a good jump target.
    public let range: NSRange

    public var id: String { "\(range.location):\(kind):\(name)" }

    /// An SF Symbol name suggested for this `kind`, for rendering in outline UIs.
    /// Falls back to a neutral symbol for kinds without a specific icon.
    public var systemImage: String {
        switch kind {
        case "struct":                        "s.square"
        case "class":                         "c.square"
        case "enum":                          "e.square"
        case "actor":                         "a.square"
        case "extension":                     "puzzlepiece.extension"
        case "protocol", "interface":         "p.square"
        case "function":                      "f.square"
        case "method":                        "m.square"
        case "property", "field", "constant": "v.square"
        case "type":                          "t.square"
        case "module", "import", "namespace": "shippingbox"
        case "heading":                       "number"
        default:                              "circle"
        }
    }

    public init(name: String, kind: String, level: Int, range: NSRange) {
        self.name = name
        self.kind = kind
        self.level = level
        self.range = range
    }
}

/// Resolves the tree-sitter query used to build an outline for a language.
enum OutlineQuery {
    /// Returns the outline query for a kind, or `nil` if none is available.
    ///
    /// Code languages reuse their bundled `tags.scm` (the convention GitHub uses
    /// for code navigation: `@definition.<kind>` wraps a declaration, `@name` is
    /// the symbol). Markdown has no tags query, so we compile a heading query
    /// that follows the same convention, encoding the level as `heading<N>`.
    static func make(for kind: DocumentKind, language: LanguageConfiguration) -> Query? {
        switch kind {
        case .markdown:
            return try? Query(language: language.language, data: Data(markdownHeadings.utf8))
        default:
            return language.queries[.custom("tags")]
        }
    }

    private static let markdownHeadings = """
    (atx_heading (atx_h1_marker) (inline) @name) @definition.heading1
    (atx_heading (atx_h2_marker) (inline) @name) @definition.heading2
    (atx_heading (atx_h3_marker) (inline) @name) @definition.heading3
    (atx_heading (atx_h4_marker) (inline) @name) @definition.heading4
    (atx_heading (atx_h5_marker) (inline) @name) @definition.heading5
    (atx_heading (atx_h6_marker) (inline) @name) @definition.heading6
    (setext_heading (paragraph) @name (setext_h1_underline)) @definition.heading1
    (setext_heading (paragraph) @name (setext_h2_underline)) @definition.heading2
    """
}
