import SwiftUI
import SwiftTreeSitter
import SwiftTreeSitterLayer

/// What Vim's keys need from whoever shows the editor.
public struct EditorVim {
    /// Shows the app's commands, which `:` asks for. The editor has no command
    /// line of its own.
    public var showCommands: (() -> Void)?

    public init(showCommands: (() -> Void)? = nil) {
        self.showCommands = showCommands
    }
}

public struct EditorConfig {
    public let language: LanguageConfiguration?
    public let layerConfiguration: LanguageLayer.Configuration
    public let theme: Theme

    /// Query used to build the document outline, if the language supports one.
    public let outlineQuery: Query?

    /// Per-kind typing rules, consulted by the platform coordinators
    /// before every edit.
    public let typingRules: [any TypingRule]

    /// Padding around the text content. Applied via the text container, so it
    /// pads the text without moving the scroll indicators. With `paper`, it is
    /// measured from the sheet's edges.
    public let padding: EdgeInsets

    /// A sheet of paper for the text to sit on, with a surround behind it
    /// (`EditorPaper`). Nil for text on the editor's plain background. Drawn on
    /// the Mac only.
    public let paper: EditorPaper?

    /// Whether the editor fills in behind its text. Off, it is clear, and what
    /// is behind the text is for whoever lays the editor out to draw. Paper
    /// is a background of its own and is drawn either way.
    public let drawsBackground: Bool

    /// Whether ⌘ and ⇧⌘ with an arrow key go to the text while the caret is in
    /// it, ahead of any shortcut the window or the menu bar has for the same
    /// keys. They are how text is moved through and selected, and an app that
    /// uses them for something of its own would otherwise take them from the
    /// editor. The Mac only: iOS already gives text the first say.
    public let claimsTextKeys: Bool

    /// Vim's keys for the text: modes, motions and operators in place of the
    /// Mac's own keys (`VimEngine` lists them). Nil for the keys as the Mac has
    /// them. The Mac only, and only in text that can be edited.
    public let vim: EditorVim?

    /// Whether the keyboard's typing assists — autocorrection and sentence
    /// auto-capitalization — apply (iOS only; macOS never rewrites what a
    /// hardware keyboard typed). Assists are suspended while the caret is
    /// in code — fences, indented/HTML blocks, front matter, inline code
    /// spans — determined from the syntax tree. Defaults to the kind's
    /// prose-ness; pass explicitly to override.
    public let isAutocorrectionEnabled: Bool

    /// Whether the text view underlines misspellings as you type.
    /// Annotation only — never modifies the text. Defaults to the kind's
    /// prose-ness; pass explicitly to override.
    public let isSpellCheckingEnabled: Bool

    /// Whether the spell-checking pass also flags grammar (macOS only —
    /// UIKit has no grammar API). Inert unless spell checking is on, so
    /// it defaults to following the resolved spell value; pass explicitly
    /// to separate them.
    public let isGrammarCheckingEnabled: Bool

    /// Whether the text accepts edits. Off, the view still highlights,
    /// selects, scrolls, and finds — a viewer for text owned elsewhere,
    /// like a session transcript the agent keeps rewriting.
    public let isEditable: Bool

    /// Whether something else is shown in the editor's place for now, such as
    /// a preview of its text. A covered editor is out of sight and out of the
    /// keyboard's way: it gives up the caret, and Find and Undo don't reach
    /// it, so nothing acts on text nobody can see. Everything about it is
    /// kept, and uncovered it is as it was left: the caret and the selection,
    /// how far it was scrolled, what can be undone, and the keyboard's
    /// attention if it had it.
    public let isCovered: Bool

    /// Measures a stretch at the start of the text that isn't in the
    /// document's language, such as a block of header lines above a note:
    /// given the text, its length in UTF-16 units, zero for none. The
    /// stretch is drawn in the theme's secondary color with no syntax
    /// colors, and typing assists stay out of it. It is asked again on
    /// every highlight pass, so it must be cheap and read only as far as
    /// it has to. The editor doesn't know what the stretch is; whoever
    /// owns the text does. Needs a kind with a grammar: plain text has no
    /// highlight pass to draw it in.
    public let preamble: ((String) -> Int)?

    public init(
        kind: DocumentKind,
        theme: Theme? = nil,
        padding: EdgeInsets = EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20),
        paper: EditorPaper? = nil,
        drawsBackground: Bool = true,
        claimsTextKeys: Bool = false,
        vim: EditorVim? = nil,
        autocorrection: Bool? = nil,
        spellChecking: Bool? = nil,
        grammarChecking: Bool? = nil,
        editable: Bool = true,
        covered: Bool = false,
        preamble: ((String) -> Int)? = nil
    ) {
        let language = Self.cache.language(for: kind)
        self.language = language
        self.layerConfiguration = LanguageLayer.Configuration(
            languageProvider: LanguageProvider().languageProvider
        )
        self.theme = theme ?? .defaultTheme
        self.outlineQuery = language.flatMap { Self.cache.outlineQuery(for: kind, language: $0) }
        self.typingRules = kind.typingRules
        self.padding = padding
        self.paper = paper
        self.drawsBackground = drawsBackground
        self.claimsTextKeys = claimsTextKeys
        self.vim = vim
        self.isAutocorrectionEnabled = autocorrection ?? kind.isProse
        self.isSpellCheckingEnabled = spellChecking ?? kind.isProse
        self.isGrammarCheckingEnabled = grammarChecking ?? self.isSpellCheckingEnabled
        self.isEditable = editable
        self.isCovered = covered
        self.preamble = preamble
    }

    /// Precompiles the language configuration and outline query for `kinds` on a
    /// background queue, populating the shared cache. Call this off the keystroke
    /// path (e.g. at app launch) so the first editor and content-type switches
    /// don't pay the one-time compile (~1.4s for Swift) on the main thread.
    /// Idempotent and safe to call repeatedly.
    public static func warmUp(_ kinds: [DocumentKind] = DocumentKind.allCases) {
        DispatchQueue.global(qos: .utility).async {
            for kind in kinds {
                guard let language = cache.language(for: kind) else { continue }
                _ = cache.outlineQuery(for: kind, language: language)
            }
        }
    }

    // Compiling a LanguageConfiguration parses all of a grammar's bundled .scm
    // queries — for Swift that's ~1.4s. EditorConfig is rebuilt on every SwiftUI
    // body render (i.e. every keystroke), so the compiled configuration and
    // outline query are memoized per kind. The results are immutable after
    // construction and safe to share across editor instances.
    private static let cache = Cache()

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        // Double-optional values: the outer level is "cached yet?", the inner
        // is "does this kind have a grammar at all?" (plaintext doesn't).
        private var languages: [DocumentKind: LanguageConfiguration?] = [:]
        private var outlines: [DocumentKind: Query?] = [:]

        func language(for kind: DocumentKind) -> LanguageConfiguration? {
            lock.lock()
            let cached = languages[kind]
            lock.unlock()
            if let cached { return cached }

            // Compile outside the lock so a slow (~1.4s) compile never blocks a
            // lookup for a different kind. A duplicate concurrent compile of the
            // same kind is harmless — the first stored result wins.
            //
            // A grammar that fails to load (missing or invalid query
            // resources) leaves the kind without a highlighter: the editor
            // still opens as plain text. The failure is cached like a
            // result, so a broken grammar costs one attempt, not one per
            // keystroke.
            let compiled: LanguageConfiguration?
            do {
                compiled = try kind.configuration()
            } catch {
                print("[editor] grammar for \(kind.rawValue) unavailable, falling back to plain text: \(error)")
                compiled = nil
            }
            lock.lock(); defer { lock.unlock() }
            if let won = languages[kind] { return won }
            languages[kind] = compiled
            return compiled
        }

        func outlineQuery(for kind: DocumentKind, language: LanguageConfiguration) -> Query? {
            lock.lock()
            let cached = outlines[kind]
            lock.unlock()
            if let cached { return cached }

            let query = OutlineQuery.make(for: kind, language: language)
            lock.lock(); defer { lock.unlock() }
            if let won = outlines[kind] { return won }
            outlines[kind] = query
            return query
        }
    }
}
