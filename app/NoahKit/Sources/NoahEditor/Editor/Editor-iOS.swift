#if !os(macOS)
import SwiftUI
import SwiftTreeSitter
import SwiftTreeSitterLayer

public struct Editor: UIViewRepresentable {
    @Binding var text: String

    public let config: EditorConfig
    let state: EditorState?

    public typealias Config = EditorConfig

    public init(text: Binding<String>, config: EditorConfig, state: EditorState? = nil) {
        self._text = text
        self.config = config
        self.state = state
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeUIView(context: Context) -> EditorView {
        let view = EditorView(
            theme: config.theme,
            language: config.language,
            layerConfiguration: config.layerConfiguration,
            outlineQuery: config.outlineQuery,
            state: state,
            padding: config.padding,
            drawsBackground: config.drawsBackground,
            isAutocorrectionEnabled: config.isAutocorrectionEnabled,
            isSpellCheckingEnabled: config.isSpellCheckingEnabled
        )
        view.highlighter?.setPreamble(config.preamble)
        view.delegate = context.coordinator
        view.text = text
        view.refreshInputTraits()
        state?.setNeedsStats(text: view.text, selectedRange: view.selectedRange)
        state?.presentFindHandler = { [weak view] in
            view?.presentFind()
        }
        state?.revealHandler = { [weak view] range in
            view?.reveal(range)
        }
        state?.takeFocusHandler = { [weak view] in
            view?.takeFocus()
        }
        state?.resignFocusHandler = { [weak view] in
            view?.resignFocus()
        }
        return view
    }

    public func updateUIView(_ view: EditorView, context: Context) {
        context.coordinator.parent = self
        let hadPreamble = view.highlighter?.preamble != nil
        view.highlighter?.setPreamble(config.preamble)
        if view.text != text {
            context.coordinator.isApplyingExternalUpdate = true
            // The whole text is assigned, and the selection put back with the text
            // it was in (`TextReplacement`): assigning leaves the caret at the end.
            let selection = TextReplacement(from: view.text, to: text)?.selection(view.selectedRange)
            view.text = text
            if let selection { view.selectedRange = selection }
            context.coordinator.isApplyingExternalUpdate = false
            // Replacing the document wholesale bypasses undo registration,
            // leaving any recorded undo ranges pointing into the old text.
            view.undoManager?.removeAllActions()
            // The caret may sit in a different syntax node after an external
            // replacement (a synced edit can grow a fence under it).
            view.refreshInputTraits()
        } else if hadPreamble != (config.preamble != nil) {
            // The caret may be in a preamble now, or out of one.
            view.refreshInputTraits()
        }
        view.typingAssistsEnabled = config.isAutocorrectionEnabled
        if view.isEditable != config.isEditable {
            view.isEditable = config.isEditable
        }
        if view.isCovered != config.isCovered {
            view.isCovered = config.isCovered
        }
        let spelling: UITextSpellCheckingType = config.isSpellCheckingEnabled ? .yes : .no
        if view.spellCheckingType != spelling {
            view.spellCheckingType = spelling
            // Input traits are read when the keyboard attaches; refresh them
            // if the view is currently first responder.
            if view.isFirstResponder { view.reloadInputViews() }
        }
    }

    public final class Coordinator: NSObject, UITextViewDelegate {
        var parent: Editor
        var isApplyingExternalUpdate = false
        var isApplyingRewrite = false

        init(_ parent: Editor) {
            self.parent = parent
        }

        public func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard !isApplyingRewrite else { return true }
            let edit = PendingEdit(
                text: textView.text as NSString,
                range: range,
                replacement: text
            )
            guard let rewrite = parent.config.typingRules.rewrite(for: edit) else {
                return true
            }
            isApplyingRewrite = true
            textView.selectedRange = rewrite.range
            textView.insertText(rewrite.text)
            textView.selectedRange = rewrite.selection
            isApplyingRewrite = false
            // Programmatic edits don't reliably notify the delegate — push
            // the binding/state update through the same path a user edit
            // takes. Harmless if UIKit also fired it: assigning an equal
            // string to the binding is a no-op.
            textViewDidChange(textView)
            return false
        }

        public func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingExternalUpdate else { return }
            parent.text = textView.text
            parent.state?.setNeedsStats(text: textView.text, selectedRange: textView.selectedRange)
        }

        public func textViewDidChangeSelection(_ textView: UITextView) {
            (textView as? EditorView)?.refreshInputTraits()
            parent.state?.setNeedsStats(text: textView.text, selectedRange: textView.selectedRange)
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            (scrollView as? EditorView)?.highlighter?.setNeedsHighlight()
        }
    }
}

public final class EditorView: UITextView {
    // Prefixed to avoid clashing with UITextView's inherited `layoutManager`
    // (TextKit 1) and `textContainer` properties.
    let tkContentStorage = NSTextContentStorage()
    let tkLayoutManager  = NSTextLayoutManager()
    let tkContainer = NSTextContainer()

    /// nil for kinds without a grammar (plain text) — the view is then just a
    /// spell-checked text view with no syntax layer.
    let highlighter: DocumentHighlighter?
    private let theme: Theme

    /// Base switch for keyboard typing assists (autocorrection and sentence
    /// auto-capitalization), from `EditorConfig`. `refreshInputTraits()`
    /// applies it, suspending the assists while the caret is in code.
    var typingAssistsEnabled: Bool {
        didSet { if typingAssistsEnabled != oldValue { refreshInputTraits() } }
    }

    init(theme: Theme, language: LanguageConfiguration?, layerConfiguration: LanguageLayer.Configuration, outlineQuery: Query?, state: EditorState?, padding: EdgeInsets, drawsBackground: Bool = true, isAutocorrectionEnabled: Bool, isSpellCheckingEnabled: Bool) {
        self.theme = theme
        self.typingAssistsEnabled = isAutocorrectionEnabled
        tkContentStorage.addTextLayoutManager(tkLayoutManager)
        tkLayoutManager.textContainer = tkContainer
        tkContainer.widthTracksTextView = true
        tkContainer.lineFragmentPadding = 0

        if let language {
            // A layer that won't build leaves the view highlighter-less —
            // plain text, still editable — rather than the app gone.
            highlighter = try? DocumentHighlighter(
                layoutManager: tkLayoutManager,
                contentStorage: tkContentStorage,
                theme: theme,
                language: language,
                layerConfiguration: layerConfiguration,
                outlineQuery: outlineQuery
            )
        } else {
            highlighter = nil
        }

        super.init(frame: .zero, textContainer: tkContainer)

        highlighter?.state = state

        font = theme.font
        // Line height rides on a paragraph style. Seed the typing attributes for
        // the empty-document case; wholesale text assignments are covered by the
        // `text` override below.
        typingAttributes[.paragraphStyle] = theme.paragraphStyle
        isEditable = true
        isScrollEnabled = true
        isFindInteractionEnabled = true
        keyboardDismissMode = .interactive
        // Extend content under the navigation/tab bars and inset it by the safe
        // area so the first/last lines aren't clipped while still scrolling under
        // the translucent bars.
        contentInsetAdjustmentBehavior = .always
        // Padding lives on the text container, so it pads the text without moving
        // the scroll indicators (which track the scroll view's bounds/safe area).
        textContainerInset = UIEdgeInsets(
            top: padding.top,
            left: padding.leading,
            bottom: padding.bottom,
            right: padding.trailing
        )
        // Syntax-rewriting system behaviors are off, explicitly and
        // unconditionally: smart quotes/dashes, substitutions, and
        // predictions silently change characters that may be syntax, and
        // several of these traits default to per-machine keyboard settings.
        // Typed conveniences belong in per-kind TypingRules. Caret-scoped
        // assists (autocorrection, auto-capitalization) are config-driven
        // and flip with the caret's syntax node — see refreshInputTraits().
        // (Spell checking only annotates, so it's config-driven.)
        autocorrectionType = isAutocorrectionEnabled ? .yes : .no
        autocapitalizationType = isAutocorrectionEnabled ? .sentences : .none
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        spellCheckingType = isSpellCheckingEnabled ? .yes : .no
        backgroundColor = drawsBackground ? .systemBackground : .clear

        tkContentStorage.textStorage?.delegate = highlighter
    }

    required init?(coder: NSCoder) { fatalError() }

    // UITextView has no defaultParagraphStyle, and assigning `text` rebuilds the
    // storage from the view's font/textColor properties only — so re-apply the
    // theme's paragraph style after every wholesale assignment. Typed text
    // inherits it from the surrounding text. The highlighter only writes .font
    // and rendering attributes, so it never clobbers this.
    public override var text: String! {
        get { super.text }
        set {
            super.text = newValue
            guard let storage = tkContentStorage.textStorage, storage.length > 0 else { return }
            storage.addAttribute(
                .paragraphStyle,
                value: theme.paragraphStyle,
                range: NSRange(location: 0, length: storage.length)
            )
        }
    }

    /// Recomputes autocorrection and auto-capitalization for the caret:
    /// on in prose, off while the caret is in code (fences, inline spans,
    /// front matter — per the syntax tree). Called on every selection
    /// change; a no-op unless the resolved traits actually differ.
    func refreshInputTraits() {
        let assists = typingAssistsEnabled
            && !(highlighter?.isCodeContext(at: selectedRange.location) ?? false)
        let correction: UITextAutocorrectionType = assists ? .yes : .no
        let capitalization: UITextAutocapitalizationType = assists ? .sentences : .none
        guard autocorrectionType != correction
            || autocapitalizationType != capitalization else { return }
        autocorrectionType = correction
        autocapitalizationType = capitalization
        // Input traits are read when the keyboard attaches; refresh them
        // if the view is currently first responder.
        if isFirstResponder { reloadInputViews() }
    }

    /// Whether something else is shown in the editor's place
    /// (`EditorConfig.isCovered`). The view is hidden rather than taken out, so
    /// it keeps its selection, its place and its undo history. The keyboard and
    /// the find navigator go with it, and the keyboard comes back with it.
    var isCovered = false {
        didSet {
            guard isCovered != oldValue else { return }
            if isCovered {
                hadFocus = isFirstResponder
                findInteraction?.dismissFindNavigator()
                resignFirstResponder()
                isHidden = true
            } else {
                isHidden = false
                if hadFocus { becomeFirstResponder() }
                hadFocus = false
            }
        }
    }

    /// Whether the keyboard was up for the editor when it was covered.
    private var hadFocus = false

    /// Presents the system find navigator (which also offers replace). Nothing
    /// is found in a covered editor.
    func presentFind() {
        guard !isCovered else { return }
        becomeFirstResponder()
        findInteraction?.presentFindNavigator(showingReplace: false)
    }

    /// Puts the caret at the start of `range`, clamped to the text, and scrolls
    /// it into view (`EditorState.reveal`). Nothing is revealed in a covered
    /// editor.
    func reveal(_ range: NSRange) {
        guard !isCovered else { return }
        let length = (text as NSString).length
        let caret = NSRange(location: min(max(0, range.location), length), length: 0)
        becomeFirstResponder()
        selectedRange = caret
        scrollRangeToVisible(caret)
    }

    /// Brings up the keyboard for the text, with the caret where it was last
    /// (`EditorState.takeFocus`). In text that hasn't been tapped that is the
    /// end, where assigning the text left it. A covered editor takes nothing.
    func takeFocus() {
        guard !isCovered, window != nil, !isFirstResponder else { return }
        becomeFirstResponder()
    }

    /// Puts the keyboard and the find navigator away when the editor has them
    /// (`EditorState.resignFocus`).
    func resignFocus() {
        findInteraction?.dismissFindNavigator()
        if isFirstResponder { resignFirstResponder() }
    }

    private var lastLayoutWidth: CGFloat = 0

    public override func layoutSubviews() {
        super.layoutSubviews()

        // Lay out the visible region synchronously so a resize/rotation doesn't
        // briefly expose blank background while TextKit 2 catches up.
        tkLayoutManager.textViewportLayoutController.layoutViewport()

        // A width change re-wraps the whole document; warm the rest in the
        // background so scrolling and the content height are ready.
        let width = bounds.width
        if width != lastLayoutWidth {
            lastLayoutWidth = width
            highlighter?.warmLayout()
        }

        highlighter?.setNeedsHighlight()
    }
}
#endif
