import SwiftUI
import SwiftTreeSitter
import SwiftTreeSitterLayer

#if os(macOS)
public typealias TextStorageEditActions = NSTextStorageEditActions
#else
public typealias TextStorageEditActions = NSTextStorage.EditActions
#endif

@MainActor
public final class DocumentHighlighter: NSObject, @MainActor NSTextStorageDelegate {

    private let layoutManager: NSTextLayoutManager
    private let contentStorage: NSTextContentStorage
    private let theme: Theme

    private var rootLayer: LanguageLayer
    private let language: LanguageConfiguration
    private let layerConfiguration: LanguageLayer.Configuration

    private let outlineQuery: Query?
    /// The state kept in sync as the document changes. Set by the editor view.
    var state: EditorState?

    /// Measures the stretch at the start of the text that isn't in the document's
    /// language (`EditorConfig.preamble`). Set through `setPreamble`.
    private(set) var preamble: ((String) -> Int)?

    private var pendingHighlight: DispatchWorkItem?
    private var pendingOutline: DispatchWorkItem?

    private var warmGeneration = 0
    private static let warmChunkLength = 5_000
    private static let largeEditThreshold = 2_000

    public init(layoutManager: NSTextLayoutManager, contentStorage: NSTextContentStorage, theme: Theme, language: LanguageConfiguration, layerConfiguration: LanguageLayer.Configuration, outlineQuery: Query? = nil) throws {
        self.layoutManager = layoutManager
        self.contentStorage = contentStorage
        self.theme = theme
        self.outlineQuery = outlineQuery
        self.language = language
        self.layerConfiguration = layerConfiguration
        self.rootLayer = try LanguageLayer(languageConfig: language, configuration: layerConfiguration)
        super.init()
    }

    public func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: TextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }

        let text = textStorage.string
        applyEditToLayer(editedRange: editedRange, delta: delta, text: text)

        if max(editedRange.length, abs(delta)) >= Self.largeEditThreshold {
            warmLayout()
        }
        setNeedsHighlight()
        setNeedsOutline()
    }

    private func applyEditToLayer(editedRange: NSRange, delta: Int, text: String) {
        let startUTF16   = editedRange.location
        let newEndUTF16  = editedRange.location + editedRange.length
        let oldEndUTF16  = newEndUTF16 - delta

        // start is the smallest of the three offsets, so a single forward walk
        // from the document start to the largest offset yields all three points —
        // avoiding three separate O(offset) walks per keystroke.
        let (startPoint, oldEndPoint, newEndPoint) = points(
            start: startUTF16, oldEnd: oldEndUTF16, newEnd: newEndUTF16, in: text
        )

        let edit = InputEdit(
            startByte:  startUTF16  * 2,
            oldEndByte: oldEndUTF16 * 2,
            newEndByte: newEndUTF16 * 2,
            startPoint: startPoint,
            oldEndPoint: oldEndPoint,
            newEndPoint: newEndPoint
        )

        // Parse only the root grammar here. Injected sub-grammars (code fences,
        // inline spans) are resolved lazily and scoped to the viewport in
        // highlightViewport() — resolving them eagerly across the whole document
        // is the dominant cost on load and on content-type switch.
        let content = LanguageLayer.Content(string: text)
        _ = rootLayer.didChangeContent(content, using: edit, resolveSublayers: false)
    }

    /// Takes the measure the editor was configured with. Whether there is one
    /// changes what is drawn; which one it is can't be told, since closures don't
    /// compare, and the text changing with it brings a pass of its own.
    func setPreamble(_ preamble: ((String) -> Int)?) {
        let changed = (self.preamble == nil) != (preamble == nil)
        self.preamble = preamble
        if changed { setNeedsHighlight() }
    }

    /// How much of `text` is preamble, in UTF-16 units.
    private func preambleLength(in text: String) -> Int {
        guard let preamble else { return 0 }
        return max(0, min(preamble(text), text.utf16.count))
    }

    public func setNeedsHighlight() {
        pendingHighlight?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pendingHighlight = nil
            self?.highlightViewport()
        }
        pendingHighlight = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.032, execute: item)
    }

    func setNeedsOutline() {
        guard state != nil, outlineQuery != nil else { return }
        pendingOutline?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pendingOutline = nil
            self?.rebuildOutline()
        }
        pendingOutline = item
        // Looser cadence than highlighting — the outline doesn't need per-frame
        // freshness, and it scans the whole document.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    /// Runs the outline query over the whole root tree and publishes the result.
    private func rebuildOutline() {
        guard let state, let outlineQuery,
              let textStorage = contentStorage.textStorage,
              let snapshot = LanguageLayerSnapshot(languageLayer: rootLayer),
              let root = snapshot.tree.rootNode
        else { return }

        let nsText = textStorage.string as NSString
        let length = nsText.length

        var items: [OutlineItem] = []
        var seen: Set<String> = []

        for match in outlineQuery.execute(node: root, in: snapshot.tree) {
            var definition: QueryCapture?
            var nameCapture: QueryCapture?
            for capture in match.captures {
                guard let name = capture.name else { continue }
                if name.hasPrefix("definition") {
                    definition = capture
                } else if name == "name" {
                    nameCapture = capture
                }
            }
            guard let definition, let definitionName = definition.name else { continue }

            // Kind is the suffix of "definition.<kind>"; a trailing digit on
            // "heading<N>" encodes the markdown level.
            var kind = String(definitionName.dropFirst("definition.".count))
            let level: Int
            if kind.hasPrefix("heading"), let n = Int(kind.dropFirst("heading".count)) {
                level = n
                kind = "heading"
            } else {
                // Infer nesting from the name node's ancestry: each enclosing
                // scope (a type body, a function block, …) is one indent level.
                // The bundled tags.scm captures the enclosing type node for
                // methods/properties, so a @definition range can't distinguish a
                // method from its class — the name node's parent chain can.
                level = Self.nestingDepth(of: nameCapture?.node) + 1
            }

            // Swift's grammar uses one node type (class_declaration) for class /
            // struct / enum / actor / extension, so tags.scm labels them all
            // "class". Recover the real keyword from the declaration_kind field so
            // the outline can tell them apart.
            if kind == "class",
               let keyword = definition.node.child(byFieldName: "declaration_kind")?.nodeType {
                kind = keyword
            } else if kind == "interface" {
                kind = "protocol"
            }

            let nameRange = nameCapture?.range ?? definition.range
            guard nameRange.location >= 0,
                  nameRange.location + nameRange.length <= length
            else { continue }

            let label = nsText.substring(with: nameRange)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { continue }

            let dedupeKey = "\(nameRange.location):\(kind):\(label)"
            guard seen.insert(dedupeKey).inserted else { continue }

            items.append(OutlineItem(name: label, kind: kind, level: level, range: nameRange))
        }

        items.sort { $0.range.location < $1.range.location }
        state.updateOutline(items)
    }

    /// The number of enclosing scopes above `node` — its outline indent depth.
    /// Walks the parent chain counting scope-introducing nodes (type bodies,
    /// function blocks). Works across grammars since it keys off node *type*
    /// rather than the query's capture ranges.
    private static func nestingDepth(of node: Node?) -> Int {
        var depth = 0
        var current = node?.parent
        while let n = current {
            if let type = n.nodeType, isScopeNode(type) { depth += 1 }
            current = n.parent
        }
        return depth
    }

    /// Whether a node type introduces a nesting scope for the outline. Matches
    /// the body/block nodes most tree-sitter grammars use (e.g. `class_body`,
    /// `statement_block`, Python's `block`/`suite`, Go's `field_declaration_list`).
    private static func isScopeNode(_ type: String) -> Bool {
        type.hasSuffix("body")
            || type.hasSuffix("block")
            || type == "suite"
            || type == "declaration_list"
            || type == "field_declaration_list"
    }

    public func warmLayout() {
        warmGeneration += 1
        let generation = warmGeneration
        DispatchQueue.main.async { [weak self] in
            self?.warmLayoutChunk(from: self?.contentStorage.documentRange.location,
                                  generation: generation)
        }
    }

    private func warmLayoutChunk(from start: NSTextLocation?, generation: Int) {
        guard generation == warmGeneration, let start else { return }

        let docEnd = contentStorage.documentRange.endLocation
        guard start.compare(docEnd) == .orderedAscending else { return }

        let end = contentStorage.location(start, offsetBy: Self.warmChunkLength) ?? docEnd
        if let range = NSTextRange(location: start, end: end) {
            layoutManager.ensureLayout(for: range)
        }

        DispatchQueue.main.async { [weak self] in
            self?.warmLayoutChunk(from: end, generation: generation)
        }
    }

    public func highlightViewport() {
        guard let textStorage = contentStorage.textStorage else { return }
        guard let visible = layoutManager.textViewportLayoutController.viewportRange else {
            return
        }
        let startOffset = contentStorage.offset(from: contentStorage.documentRange.location, to: visible.location)
        let endOffset   = contentStorage.offset(from: contentStorage.documentRange.location, to: visible.endLocation)
        let nsRange = NSRange(location: startOffset, length: endOffset - startOffset)
        let documentNS = NSRange(location: 0, length: textStorage.length)
        let visibleNS = NSIntersectionRange(nsRange, documentNS)

        let text = textStorage.string
        let provider = text.predicateTextProvider
        let querySet = IndexSet(integersIn: Range(visibleNS) ?? 0..<0)

        // Resolve injected sub-grammars for just the visible range (parses the
        // code fences / inline spans currently on screen). This is what keeps
        // load and content-type switching fast; off-screen injections resolve as
        // they scroll into view.
        let content = LanguageLayer.Content(string: text)
        _ = try? rootLayer.resolveSublayers(with: content, in: querySet)
        if sublayersAreStale(in: visibleNS, provider: provider) {
            rebuildLayer(with: text, in: querySet)
        }

        guard let snapshot = rootLayer.snapshot(in: querySet) else { return }

        // Gather highlights per language layer so each capture is tagged with the
        // language that produced it. Injected languages (e.g. a Swift fence inside
        // Markdown) are their own layers — that's what makes per-language and
        // nested styling work. Parents are enumerated before children, so deeper
        // (injected) styles are applied last and win on overlap.
        //
        // The preamble isn't in the document's language, so whatever the grammar
        // made of it is dropped: a capture that starts inside it begins where it ends.
        let preamble = preambleLength(in: text)
        var styled: [(Style, NSRange)] = []
        snapshot.enumerateSnapshots(in: querySet) { layerSnapshot in
            let language = layerSnapshot.data.name
            guard let highlights = try? layerSnapshot.highlights(in: visibleNS, provider: provider) else {
                return
            }
            for namedRange in highlights {
                guard let style = theme.style(for: namedRange.name, language: language) else { continue }
                let start = max(namedRange.range.location, preamble)
                let end = NSMaxRange(namedRange.range)
                guard end > start else { continue }
                styled.append((style, NSRange(location: start, length: end - start)))
            }
        }

        // Pass 1: font traits live on the text storage because TextKit 2 ignores
        // .font as a rendering attribute (bold/italic affect layout). The text
        // storage doesn't diff writes — re-adding an unchanged font is still an
        // edit that invalidates the range's layout, and since this pass runs on
        // every scroll tick, those invalidations make the text view re-anchor
        // its viewport and yank the scroll position mid-scroll. So compute the
        // font each visible position should have and write only the runs that
        // differ; steady-state scrolling writes nothing.
        var desiredFonts = [ThemeFont](repeating: theme.font, count: visibleNS.length)
        for (style, range) in styled where style.bold || style.italic {
            let clamped = NSIntersectionRange(range, visibleNS)
            guard clamped.length > 0 else { continue }
            let font = theme.font(bold: style.bold, italic: style.italic)
            for i in (clamped.location - visibleNS.location)..<(clamped.location + clamped.length - visibleNS.location) {
                desiredFonts[i] = font
            }
        }
        var mismatched: [(NSRange, ThemeFont)] = []
        textStorage.enumerateAttribute(.font, in: visibleNS, options: []) { value, range, _ in
            let existing = value as? ThemeFont
            var i = range.location
            while i < range.location + range.length {
                let want = desiredFonts[i - visibleNS.location]
                var j = i
                while j < range.location + range.length, desiredFonts[j - visibleNS.location] == want { j += 1 }
                if existing != want {
                    mismatched.append((NSRange(location: i, length: j - i), want))
                }
                i = j
            }
        }
        if !mismatched.isEmpty {
            textStorage.beginEditing()
            for (range, font) in mismatched {
                textStorage.addAttribute(.font, value: font, range: range)
            }
            textStorage.endEditing()
        }

        // Pass 2: color and decorations are non-layout rendering attributes. A
        // capture node can extend past the viewport (e.g. a partially scrolled
        // code fence); applying a rendering attribute to a range outside the
        // laid-out viewport crashes the layout manager's run storage, so clip
        // every range to the visible range first.
        layoutManager.setRenderingAttributes([.foregroundColor: theme.foreground], for: visible)
        for (style, range) in styled {
            let clipped = NSIntersectionRange(range, visibleNS)
            guard clipped.length > 0, let textRange = textRange(for: clipped) else { continue }
            if let color = style.color {
                layoutManager.addRenderingAttribute(.foregroundColor, value: color, for: textRange)
            }
            if style.underline {
                layoutManager.addRenderingAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, for: textRange)
            }
            if style.strikethrough {
                layoutManager.addRenderingAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, for: textRange)
            }
        }

        // The preamble reads as apart from the document: one quiet color, nothing else.
        let dimmed = NSIntersectionRange(NSRange(location: 0, length: preamble), visibleNS)
        if dimmed.length > 0, let textRange = textRange(for: dimmed) {
            layoutManager.addRenderingAttribute(.foregroundColor, value: theme.secondary, for: textRange)
        }
    }

    /// Whether the injected layers have drifted from the injections the root
    /// tree now has in `range`. LanguageLayer keeps one layer per language
    /// for every fence (or inline span) of it, and merges a re-resolved range
    /// only over an old one with the same start. An edit that moves a start —
    /// typing at the very start of a fence's content shifts the old range
    /// past the new text — leaves both, tree-sitter rejects the overlapping
    /// set, and the layer keeps parsing its stale ranges: colors land on the
    /// wrong characters and later fences lose highlighting. A deleted fence's
    /// range also lingers over whatever text replaces it.
    private func sublayersAreStale(in range: NSRange, provider: @escaping SwiftTreeSitter.Predicate.TextProvider) -> Bool {
        let set = IndexSet(integersIn: Range(range) ?? 0..<0)
        guard let snapshot = rootLayer.snapshot(in: set),
              let matches = try? snapshot.rootSnapshot.executeQuery(.injections, in: set)
        else { return false }

        let bytes = UInt32(range.location * 2)..<UInt32(NSMaxRange(range) * 2)
        func relevant(_ r: Range<UInt32>) -> Bool { !r.isEmpty && r.overlaps(bytes) }

        let expected = Set(matches.injections(with: provider)
            .filter { layerConfiguration.languageProvider($0.name) != nil }
            .map(\.tsRange.bytes)
            .filter(relevant))
        let actual = Set(snapshot.sublayerSnapshots
            .flatMap { $0.rootSnapshot.tree.includedRanges.map(\.bytes) }
            .filter(relevant))
        return expected != actual
    }

    /// Replaces the layer tree with a fresh parse of `text` and resolves
    /// its injections in `set` — the only way to drop stale sublayer ranges.
    /// Off-screen injections resolve as they scroll into view, as on load.
    private func rebuildLayer(with text: String, in set: IndexSet) {
        guard let layer = try? LanguageLayer(languageConfig: language, configuration: layerConfiguration) else { return }
        let content = LanguageLayer.Content(string: text)
        let length = text.utf16.count
        let (_, _, end) = points(start: 0, oldEnd: 0, newEnd: length, in: text)
        let edit = InputEdit(startByte: 0, oldEndByte: 0, newEndByte: length * 2,
                             startPoint: .zero, oldEndPoint: .zero, newEndPoint: end)
        _ = layer.didChangeContent(content, using: edit, resolveSublayers: false)
        _ = try? layer.resolveSublayers(with: content, in: set)
        rootLayer = layer
    }

    /// Node types whose contents are machine text rather than prose — the
    /// places keyboard typing assists (autocorrection, auto-capitalization)
    /// should stay out of. Markdown block grammar: fences, indented code,
    /// raw HTML, YAML/TOML front matter. Inline grammar: code spans, link
    /// destinations, autolinks.
    private static let codeNodeTypes: Set<String> = [
        "fenced_code_block",
        "indented_code_block",
        "html_block",
        "minus_metadata",
        "plus_metadata",
        "code_span",
        "link_destination",
        "uri_autolink",
    ]

    /// Layer names whose text is prose. Any *other* sublayer containing the
    /// caret is an injected language (a fence's Swift, say) — code by
    /// definition, whether or not a node type above matches.
    private static let proseLayers: Set<String> = ["Markdown", "MarkdownInline"]

    /// Whether `location` (a UTF-16 offset, normally the caret) sits in code
    /// rather than prose. Keyed off the character *before* the caret — the
    /// node a typed character would extend — because block nodes like an
    /// unclosed fence end exactly at the caret while you type inside them.
    /// The root layer re-parses synchronously on every edit, so by the time
    /// selection callbacks fire the answer is current.
    func isCodeContext(at location: Int) -> Bool {
        guard let textStorage = contentStorage.textStorage else { return false }
        let text = textStorage.string as NSString
        let caret = max(0, min(location, text.length))
        // The preamble is machine text, whatever the grammar takes it for. At its
        // very end the caret is at the start of the document proper.
        if caret < preambleLength(in: textStorage.string) { return true }
        let caretByte = UInt32(caret) * 2
        let queryBytes = caret > 0 ? (caretByte - 2)..<caretByte : caretByte..<caretByte

        // Injections at the caret are normally resolved by viewport
        // highlighting already; resolving a caret-sized window is cheap when
        // they are, and covers a jump that lands before the first highlight.
        let window = IndexSet(integersIn: max(0, caret - 1)..<min(text.length, caret + 1))
        _ = try? rootLayer.resolveSublayers(with: LanguageLayer.Content(string: textStorage.string), in: window)
        guard let snapshot = rootLayer.snapshot(in: window) else { return false }

        var inCode = false
        snapshot.enumerateSnapshots(in: window) { layer in
            guard !inCode, let root = layer.tree.rootNode else { return }
            if layer.depth > 0 {
                // enumerateSnapshots visits every sublayer regardless of the
                // set, and a sublayer's root node spans from its first
                // injected range to its last — containment has to be checked
                // against the layer's actual included ranges.
                let contains = layer.tree.includedRanges.contains {
                    $0.bytes.lowerBound <= queryBytes.lowerBound
                        && queryBytes.upperBound <= $0.bytes.upperBound
                }
                guard contains else { return }
                if !Self.proseLayers.contains(layer.data.name) {
                    inCode = true
                    return
                }
            }
            var node = root.descendant(in: queryBytes)
            while let current = node {
                if let type = current.nodeType, Self.codeNodeTypes.contains(type) {
                    inCode = true
                    return
                }
                node = current.parent
            }
        }
        if inCode { return true }

        // An inline code span doesn't exist in the tree until its closing
        // backtick is typed — exactly the window in which autocorrect would
        // mangle its contents (and the closing backtick itself would commit
        // a pending correction). Treat an odd number of unescaped backticks
        // before the caret on its line as an in-progress span.
        guard snapshot.rootSnapshot.data.name == "Markdown" else { return false }
        return Self.hasOpenBacktick(before: caret, in: text)
    }

    /// Whether the caret's line holds an odd number of unescaped backticks
    /// before the caret — i.e. the caret is inside a span being typed.
    private static func hasOpenBacktick(before caret: Int, in text: NSString) -> Bool {
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        var open = false
        var index = line.location
        while index < caret {
            switch text.character(at: index) {
            case 0x5C: index += 2            // backslash: skip the escaped char
            case 0x60: open.toggle(); index += 1  // backtick
            default: index += 1
            }
        }
        return open
    }

    private func textRange(for nsRange: NSRange) -> NSTextRange? {
        let docStart = contentStorage.documentRange.location
        guard let start = contentStorage.location(docStart, offsetBy: nsRange.location),
              let end   = contentStorage.location(start, offsetBy: nsRange.length)
        else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// Computes the tree-sitter points (row + byte column, 2 bytes per UTF-16
    /// unit) for three offsets in one forward pass. `start` is assumed to be the
    /// smallest, so the single O(maxOffset) walk replaces three O(offset) walks.
    private func points(start: Int, oldEnd: Int, newEnd: Int, in text: String) -> (Point, Point, Point) {
        let units = text.utf16
        let count = units.count
        let s = max(0, min(start, count))
        let oe = max(0, min(oldEnd, count))
        let ne = max(0, min(newEnd, count))
        let limit = max(s, max(oe, ne))

        var startPoint = Point.zero
        var oldEndPoint = Point.zero
        var newEndPoint = Point.zero

        var index = units.startIndex
        var position = 0
        var row = 0
        var column = 0
        while true {
            if position == s { startPoint = Point(row: row, column: column) }
            if position == oe { oldEndPoint = Point(row: row, column: column) }
            if position == ne { newEndPoint = Point(row: row, column: column) }
            if position == limit { break }
            if units[index] == 0x0A { row += 1; column = 0 } else { column += 2 }
            index = units.index(after: index)
            position += 1
        }
        return (startPoint, oldEndPoint, newEndPoint)
    }
}
