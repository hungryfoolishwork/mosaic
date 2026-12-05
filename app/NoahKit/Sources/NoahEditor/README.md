# NoahEditor

NoahEditor is the text-editing surface: a SwiftUI `Editor` view over the native text stack (`NSTextView` on macOS, `UITextView` on iOS, both on TextKit 2) with tree-sitter syntax highlighting. It is deliberately file-agnostic — it binds a plain `String` and knows nothing about files, commits, or sync. NoahKit owns the pairing of an editor to a file (`Files/FileEditing.swift`): loading, saving, and what happens when the file changes on disk while it's open.

Ported from Wild's WildEditor (2026-12-05), which came from Keep's KeepEditor.

## Surface

- **`Editor(text:config:state:)`** — the view. `EditorConfig` picks the language, theme, and padding; grammar and outline queries are cached per `DocumentKind`. `drawsBackground: false` leaves the editor clear, for whoever lays it out to draw what is behind the text, as a pane does in Noah. `claimsTextKeys: true` keeps ⌘ and ⇧⌘ with an arrow key for the text while the caret is in it, in an app whose own shortcuts use those keys (the Mac only). `paper:` puts the text on a sheet of paper with a surround behind it (`EditorPaper`): the sheet keeps a margin at the top and sides, stops widening at a set width, and scrolls with the text. The Mac draws it; iOS ignores it. `editable: false` makes it a highlighting viewer. `covered: true` says something else is shown in its place for now, such as a preview: the editor goes out of sight and gives up the caret, so nothing acts on text nobody can see, and uncovered it is as it was left, with its selection, its scroll position, what it can undo, and the caret if it had it. The text has an undo history of its own on both platforms, reached while the caret is in it; on the Mac that keeps Undo elsewhere in the window, or over a covered editor, from changing it. When the bound string is changed from outside (a reload, a stretch shown or put away above the rest), the selection stays with the text it was in (`TextReplacement`) and undo history is dropped; on the Mac only the stretch that differs is replaced.
- **`EditorConfig.preamble`** — a measure, given the text, of a stretch at its start that isn't in the document's language, such as a block of header lines above a note. The stretch is drawn in `Theme.secondary` with no syntax colors, and typing assists stay out of it. The editor doesn't know what the stretch is; it asks on every highlight pass, so the measure must be cheap. Plain text, which has no highlight pass, doesn't draw one.
- **`EditorState`** — the external surface for one document: live read-models the editor pushes out (`stats` — characters, words, lines, caret position; `outline`) and the commands you send in (`presentFind`; `reveal`, which puts the caret at an outline item's range and scrolls there; and `resignFocus`, which gives the caret up). `@Observable`, so SwiftUI re-renders whatever reads a changed property.
- **`DocumentKind`** — the bundled grammars: Markdown (with its inline grammar), Swift, JSON, Bash, plus grammarless plain text. `DocumentKind(filename:)` picks one by extension. Injections resolve through the same set, so a Swift fence inside Markdown is highlighted as Swift; a fence in a language that isn't bundled shows as plain code.
- **`Theme`** — maps tree-sitter capture names to styles, with most-specific-wins fallback (`text.title.1` → `text.title` → `text`) and per-language overrides. Themes load from JSON (`Themes/default_macos.json`, `Themes/default_ios.json`).

## Grammars

Each grammar is a package with a generated C parser, compiled into the app and loaded on first use (Swift's takes about a second, so `EditorConfig.warmUp` can do it off the main thread). Keep bundles eight; Noah, like Wild, keeps four:

- **Markdown** — what people write.
- **Swift**, **JSON**, **Bash** — the fences that turn up most in Markdown, and files of their own in a workspace, each a single package.

Dropped: CSS, Go, HTML, JavaScript, Python. Adding one back is a package dependency, a case in `DocumentKind`, and its names in `init(injectionName:)`.

## Design rules

- **Highlighting must never block typing.** `DocumentHighlighter` listens to text-storage edits and re-highlights incrementally and asynchronously (debounced, chunked warm-up for large documents); styles are applied as rendering attributes through the layout manager, not by rewriting the string.
- **Monospaced font only.** Bold/italic swap fonts, which is only safe without re-layout because regular and bold share advance widths.
- **The editor edits; it does not interpret.** No preview, no structure editing, no file semantics — those belong to NoahKit. Per-kind typing rules may rewrite the keystroke being made (list continuation in Markdown), but never touch text the user isn't editing.
- **Syntax-rewriting system behaviors (smart quotes/dashes, substitutions, smart insert/delete, predictions) are always off** — they silently change characters that may be syntax; typed conveniences are per-kind typing rules. Caret-scoped keyboard assists — autocorrection and sentence auto-capitalization — only touch the word being typed and flow through the same edit path as a keystroke, so they're config-driven like spell checking: on for prose kinds on iOS (`EditorConfig.isAutocorrectionEnabled`), never on macOS, and suspended whenever the syntax tree places the caret in code — fences, indented/HTML blocks, front matter, inline code spans (plus an open-backtick heuristic for the span being typed, which the tree can't see until it closes). Spell and grammar checking only annotate, so they're config-driven: on for prose kinds, off for code, with grammar following spell unless separated (`EditorConfig.isSpellCheckingEnabled` / `isGrammarCheckingEnabled`).

## Tests

`make test`, or `swift test --filter NoahEditorTests` from `app/NoahKit`. Under `swift test` only grammars with vendored queries (`Queries/Markdown`) load; the others fall back to plain text, which `EditorConfigFallbackTests` checks the editor survives.
