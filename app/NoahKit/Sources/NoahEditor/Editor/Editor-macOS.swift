#if os(macOS)
import SwiftUI
import SwiftTreeSitter
import SwiftTreeSitterLayer

public struct Editor: NSViewRepresentable {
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

    public func makeNSView(context: Context) -> EditorView {
        let view = EditorView(
            frame: .zero,
            theme: config.theme,
            language: config.language,
            layerConfiguration: config.layerConfiguration,
            outlineQuery: config.outlineQuery,
            state: state,
            padding: config.padding,
            paper: config.paper,
            drawsBackground: config.drawsBackground,
            isSpellCheckingEnabled: config.isSpellCheckingEnabled,
            isGrammarCheckingEnabled: config.isGrammarCheckingEnabled
        )
        view.highlighter?.setPreamble(config.preamble)
        view.claimsTextKeys = config.claimsTextKeys
        view.textView.delegate = context.coordinator
        view.textView.string = text
        // Assigning leaves the caret at the end. A text nobody has clicked in
        // starts with it at the top, where the text is showing.
        view.textView.setSelectedRange(NSRange(location: 0, length: 0))
        view.vim = config.vim
        state?.setNeedsStats(text: view.textView.string, selectedRange: view.textView.selectedRange())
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

    public func updateNSView(_ view: EditorView, context: Context) {
        context.coordinator.parent = self
        view.highlighter?.setPreamble(config.preamble)
        if view.textView.string != text {
            context.coordinator.isApplyingExternalUpdate = true
            view.replaceText(with: text)
            context.coordinator.isApplyingExternalUpdate = false
            // Replacing text from outside bypasses undo registration,
            // leaving any recorded undo ranges pointing into the old text.
            view.textView.undoManager?.removeAllActions()
        }
        // Compare before assigning: updateNSView runs on every SwiftUI
        // render, and re-enabling spell checking re-schedules a document
        // recheck even when the value hasn't changed.
        if view.textView.isContinuousSpellCheckingEnabled != config.isSpellCheckingEnabled {
            view.textView.isContinuousSpellCheckingEnabled = config.isSpellCheckingEnabled
        }
        if view.textView.isGrammarCheckingEnabled != config.isGrammarCheckingEnabled {
            view.textView.isGrammarCheckingEnabled = config.isGrammarCheckingEnabled
        }
        if view.textView.isEditable != config.isEditable {
            view.textView.isEditable = config.isEditable
        }
        if view.isCovered != config.isCovered {
            view.isCovered = config.isCovered
        }
        if view.claimsTextKeys != config.claimsTextKeys {
            view.claimsTextKeys = config.claimsTextKeys
        }
        view.vim = config.vim
    }

    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: Editor
        var isApplyingExternalUpdate = false
        var isApplyingRewrite = false

        /// What can be undone in this editor's text, kept apart from the
        /// window's. Undo in the menu goes by whatever has the keyboard's
        /// attention, so it reaches this text while the caret is in it and
        /// not otherwise: not from another view in the window, and not while
        /// the editor is covered.
        let undoManager: EditorUndoManager

        @MainActor
        init(_ parent: Editor) {
            self.parent = parent
            self.undoManager = EditorUndoManager()
        }

        public func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        public func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedRange: NSRange,
            replacementString: String?
        ) -> Bool {
            // nil replacement means an attributes-only change; and while a
            // rewrite is being applied, insertText re-enters this method —
            // let the rewrite itself through untouched. A Vim command's edits
            // aren't typing, and the rules leave them alone.
            guard !isApplyingRewrite, (textView as? PaddedTextView)?.bypassesTypingRules != true,
                  let replacement = replacementString else {
                return true
            }
            let edit = PendingEdit(
                text: textView.string as NSString,
                range: affectedRange,
                replacement: replacement
            )
            guard let rewrite = parent.config.typingRules.rewrite(for: edit) else {
                return true
            }
            isApplyingRewrite = true
            textView.insertText(rewrite.text, replacementRange: rewrite.range)
            textView.setSelectedRange(rewrite.selection)
            isApplyingRewrite = false
            return false
        }

        public func textDidChange(_ notification: Notification) {
            guard !isApplyingExternalUpdate, let tv = notification.object as? NSTextView else {
                return
            }
            parent.text = tv.string
            parent.state?.setNeedsStats(text: tv.string, selectedRange: tv.selectedRange())
        }

        public func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.state?.setNeedsStats(text: tv.string, selectedRange: tv.selectedRange())
        }
    }
}

/// The editor's undo history, which can keep one step open over several key presses.
///
/// Undo groups what changes in one event into one step. A step that is held takes in every
/// change until it is let go, so that what is typed in Vim's insert mode is undone with the
/// command that began it. Undo and Redo let it go first: an undo manager refuses to undo with
/// a group still open.
public final class EditorUndoManager: UndoManager {
    private var isHolding = false

    /// Starts a step that stays open until `releaseGroup`.
    func holdGroup() {
        guard !isHolding else { return }
        // Opened by hand in an event, the group outlives the event: grouping by event closes
        // only as many groups as it opened.
        beginUndoGrouping()
        isHolding = true
    }

    /// Ends the step `holdGroup` started. Does nothing when it has ended already.
    func releaseGroup() {
        guard isHolding else { return }
        isHolding = false
        if groupingLevel > 0 { endUndoGrouping() }
    }

    public override func undo() {
        releaseGroup()
        super.undo()
    }

    public override func redo() {
        releaseGroup()
        super.redo()
    }

    public override func removeAllActions() {
        // The history is thrown away, and the open step with it.
        isHolding = false
        super.removeAllActions()
    }
}

public final class EditorView: NSView {
    let contentStorage = NSTextContentStorage()
    let layoutManager  = NSTextLayoutManager()
    let textContainer  = NSTextContainer()
    let textView: PaddedTextView
    let scrollView = NSScrollView()

    /// nil for kinds without a grammar (plain text) — the view is then just a
    /// spell-checked text view with no syntax layer.
    let highlighter: DocumentHighlighter?

    init(frame: NSRect, theme: Theme, language: LanguageConfiguration?, layerConfiguration: LanguageLayer.Configuration, outlineQuery: Query?, state: EditorState?, padding: EdgeInsets, paper: EditorPaper? = nil, drawsBackground: Bool = true, isSpellCheckingEnabled: Bool, isGrammarCheckingEnabled: Bool) {
        contentStorage.addTextLayoutManager(layoutManager)

        layoutManager.textContainer = textContainer

        textContainer.widthTracksTextView = true
        textContainer.size = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textContainer.lineFragmentPadding = 0

        let textView = PaddedTextView(frame: frame, textContainer: textContainer)
        self.textView = textView
        textView.isRichText = false
        // Text-mutating system behaviors are off, explicitly and
        // unconditionally: a substitution is a real document edit that syncs,
        // and several of these default to per-machine System Settings. Typed
        // conveniences belong in per-kind TypingRules, not AppKit globals.
        // (Spell and grammar checking only annotate, so they're config-driven.)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.inlinePredictionType = .no
        textView.isContinuousSpellCheckingEnabled = isSpellCheckingEnabled
        textView.isGrammarCheckingEnabled = isGrammarCheckingEnabled
        textView.font = theme.font
        // Line height rides on a paragraph style. The view is plain text, so
        // setting it as a typing attribute before any string assignment applies
        // it uniformly to the whole document and to typed text.
        textView.defaultParagraphStyle = theme.paragraphStyle
        textView.typingAttributes[.paragraphStyle] = theme.paragraphStyle

        // Padding lives on the text container, so it pads the text without
        // affecting the scrollers. PaddedTextView turns it, and the paper's
        // margins with it, into the container's inset and origin.
        textView.padding = padding
        textView.paper = paper
        // The sheet is the text's background, and the text view draws it
        // (`PaddedTextView.draw`); what shows around it is the scroll view's.
        if paper != nil || !drawsBackground {
            textView.drawsBackground = false
        }

        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        // Incremental search stays off: under TextKit 2 its dimming veil
        // renders without the spotlight cutouts, greying out the document
        // with no visible matches.
        textView.usesFindBar = true

        if let language {
            // A layer that won't build leaves the view highlighter-less —
            // plain text, still editable — rather than the app gone.
            highlighter = try? DocumentHighlighter(
                layoutManager: layoutManager,
                contentStorage: contentStorage,
                theme: theme,
                language: language,
                layerConfiguration: layerConfiguration,
                outlineQuery: outlineQuery
            )
        } else {
            highlighter = nil
        }

        super.init(frame: frame)

        highlighter?.state = state

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        // Where the editor goes is for whoever lays it out to say. Put under a
        // window's title bar on purpose, it starts at the top of the window:
        // the scroll view doesn't move the text down past the bar again.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.automaticallyAdjustsContentInsets = false
        // After the text view is in: a text view hands its own background to
        // the scroll view it is put in.
        if let paper {
            scrollView.drawsBackground = true
            scrollView.backgroundColor = paper.surround
        } else if !drawsBackground {
            scrollView.drawsBackground = false
        }
        addSubview(scrollView)
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        textView.insetsUpdate()

        if let highlighter {
            contentStorage.textStorage?.delegate = highlighter

            let clip = scrollView.contentView
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak highlighter] _ in
                MainActor.assumeIsolated {
                    highlighter?.setNeedsHighlight()
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Makes the document `text`, which came from outside the editor: a reload
    /// from disk, or a stretch shown or put away above the rest. Only what
    /// differs is replaced, so the rest keeps its layout and its colors, and the
    /// selection stays with the text it was in (`TextReplacement`).
    func replaceText(with text: String) {
        guard let edit = TextReplacement(from: textView.string, to: text) else { return }
        // Text put into an empty document has no neighbour to take its font and line
        // height from; assigning the string gives it the view's own.
        guard !textView.string.isEmpty else {
            textView.string = text
            return
        }
        let selection = edit.selection(textView.selectedRange())
        textView.replaceCharacters(in: edit.range, with: edit.text)
        // What was put in took its neighbour's attributes, which may be a heading's
        // bold. The highlighter gives each visible stretch its font; this is for
        // the rest.
        let inserted = NSRange(location: edit.range.location, length: (edit.text as NSString).length)
        if inserted.length > 0, let font = textView.font {
            textView.textStorage?.addAttribute(.font, value: font, range: inserted)
        }
        textView.setSelectedRange(selection)
    }

    /// Whether something else is shown in the editor's place
    /// (`EditorConfig.isCovered`). The scroll view is hidden rather than taken
    /// out, so the text view in it keeps its selection, its place and its undo
    /// history, and a find bar that was open comes back with it.
    var isCovered = false {
        didSet {
            guard isCovered != oldValue else { return }
            if isCovered {
                // The caret is given up before the view is hidden, or AppKit
                // would hand it to whichever view comes next in the window.
                if let window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: self) {
                    hadFocus = true
                    window.makeFirstResponder(nil)
                }
                scrollView.isHidden = true
            } else {
                scrollView.isHidden = false
                if hadFocus { window?.makeFirstResponder(textView) }
                hadFocus = false
            }
        }
    }

    /// Whether the caret was in the editor, or in its find bar, when it was covered.
    private var hadFocus = false

    /// Shows the find bar with its search field focused. `performTextFinderAction`
    /// reads the action from the sender's `tag`, so send it a stand-in menu item.
    /// Nothing is found in a covered editor.
    func presentFind() {
        guard !isCovered else { return }
        window?.makeFirstResponder(textView)
        let sender = NSMenuItem()
        sender.tag = NSTextFinder.Action.showFindInterface.rawValue
        textView.performTextFinderAction(sender)
    }

    /// Puts the caret at the start of `range`, clamped to the text, and scrolls
    /// it into view (`EditorState.reveal`). Nothing is revealed in a covered
    /// editor.
    func reveal(_ range: NSRange) {
        guard !isCovered else { return }
        let length = (textView.string as NSString).length
        let caret = NSRange(location: min(max(0, range.location), length), length: 0)
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(caret)
        textView.scrollRangeToVisible(caret)
    }

    /// Puts the caret in the text where it was last, without a click and
    /// without scrolling (`EditorState.takeFocus`). The editor's find bar keeps
    /// the keyboard when it has it, and a covered editor takes nothing. A key
    /// pressed before this types nothing (`PaddedTextView.tookKeyboardAt`).
    func takeFocus() {
        guard !isCovered, let window else { return }
        if let responder = window.firstResponder as? NSView, responder.isDescendant(of: self) { return }
        guard window.makeFirstResponder(textView) else { return }
        textView.tookKeyboardAt = ProcessInfo.processInfo.systemUptime
    }

    /// Gives up the caret when the editor or its find bar has it
    /// (`EditorState.resignFocus`).
    func resignFocus() {
        guard let window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: self) else { return }
        window.makeFirstResponder(nil)
    }

    // MARK: Vim

    /// Vim's keys for the text (`EditorConfig.vim`). Nil is the keys as the Mac
    /// has them. Turning them off in insert mode leaves the caret where it is.
    var vim: EditorVim? {
        didSet {
            guard let vim else {
                textView.vim?.detach()
                textView.vim = nil
                return
            }
            if textView.vim == nil { textView.vim = VimController(textView: textView) }
            textView.vim?.showCommands = vim.showCommands
        }
    }

    // MARK: Text keys

    /// Whether ⌘ and ⇧⌘ with an arrow key are the text's while the caret is in
    /// it (`EditorConfig.claimsTextKeys`).
    var claimsTextKeys = false {
        didSet { keyMonitorUpdate() }
    }

    private var keyMonitor: Any?

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyMonitorUpdate()
    }

    /// Listens for key downs while the keys are claimed and the editor is in a
    /// window. A key with ⌘ is offered to the window's shortcuts and the menu
    /// bar before the text view hears of it, so the ones the text wants are
    /// caught as they arrive and handed straight to it.
    private func keyMonitorUpdate() {
        let isWanted = claimsTextKeys && window != nil
        if isWanted, keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isTextKey(event) else { return event }
                self.textView.keyDown(with: event)
                return nil
            }
        } else if !isWanted, let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    /// Whether a key down is one the text takes ahead of the window: an arrow
    /// with ⌘, or with ⇧⌘, while the caret is in this editor's text.
    func isTextKey(_ event: NSEvent) -> Bool {
        guard !isCovered, let window, event.window === window, window.firstResponder === textView else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .command || modifiers == [.command, .shift] else { return false }
        // Left, right, down and up.
        return (123...126).contains(event.keyCode)
    }

    private var lastLayoutWidth: CGFloat = 0

    public override func layout() {
        super.layout()

        // The sheet is placed across the editor's width, which may just have
        // changed.
        textView.insetsUpdate()

        // Lay out the visible region synchronously so a resize doesn't briefly
        // expose the scroll view's blank background while TextKit 2 catches up.
        layoutManager.textViewportLayoutController.layoutViewport()
        textView.vim?.caretUpdate()

        // A width change re-wraps the whole document; warm the rest in the
        // background so scrolling and the document height are ready, not just the
        // current viewport. (Height-only changes don't re-wrap.)
        let width = scrollView.contentView.bounds.width
        if width != lastLayoutWidth {
            lastLayoutWidth = width
            highlighter?.warmLayout()
        }

        highlighter?.setNeedsHighlight()
    }
}

/// NSTextView whose `textContainerInset` is symmetric (NSSize), so asymmetric
/// padding (different top/bottom or leading/trailing) is achieved by offsetting
/// the text container's origin. Combined with a symmetric inset of the averaged
/// edges, this yields the exact requested padding on every side.
///
/// With `paper` it also draws the sheet the text sits on. The text view stays
/// the scroll view's document, as wide as the scroll view shows, and the sheet
/// is its background: the margins around the sheet are added to the padding,
/// so the text is laid out inside the sheet, and the sheet scrolls because the
/// text view does. The surround is the scroll view's background.
final class PaddedTextView: NSTextView {
    var padding = EdgeInsets() {
        didSet { insetsUpdate() }
    }

    var paper: EditorPaper? {
        didSet { insetsUpdate() }
    }

    /// When the editor took the keyboard for itself (`EditorView.takeFocus`),
    /// in seconds since the system started, which is how a key is stamped.
    /// Nil once a key has been pressed since, and in text that got the
    /// keyboard by a click.
    ///
    /// A click in the text means the person is ready to type. The editor
    /// taking the keyboard doesn't, and a key pressed before it did was meant
    /// for whatever was in front then, so it is kept out of the text. That is
    /// the key that brought the editor up when it is still held, whose repeats
    /// arrive here for as long as it is: they are dropped until a key is
    /// pressed afresh. It is also a key pressed just before, which the app was
    /// too busy to hear of until now.
    var tookKeyboardAt: TimeInterval?

    /// How long after the keyboard is taken a key stamped before then is still
    /// dropped. One that was waiting arrives at once, so the stamp is trusted
    /// no longer than this.
    private static let lateKeyAllowance: TimeInterval = 1

    override func keyDown(with event: NSEvent) {
        if let tookKeyboardAt {
            let isLate = event.timestamp < tookKeyboardAt
                && ProcessInfo.processInfo.systemUptime - tookKeyboardAt < Self.lateKeyAllowance
            if event.isARepeat || isLate { return }
            self.tookKeyboardAt = nil
        }
        if let vim, vim.handle(event) { return }
        super.keyDown(with: event)
    }

    /// Reads the keys as Vim's when there is one (`EditorView.vim`).
    var vim: VimController?

    /// Whether edits are being made that the typing rules should leave alone: a
    /// Vim command's, which nobody typed.
    var bypassesTypingRules = false

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        // A drag is looked at once, when it is over.
        if !stillSelectingFlag { vim?.selectionDidChange() }
    }

    override func didChangeText() {
        super.didChangeText()
        vim?.caretUpdate()
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { vim?.focusDidChange(isFocused: true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { vim?.focusDidChange(isFocused: false) }
        return resigned
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        vim?.caretUpdate()
    }

    /// The room kept on each side of the text: the padding, and with paper
    /// the surround's margins and whatever is left over beside a sheet that
    /// has stopped widening.
    private(set) var insets = EdgeInsets()

    override var textContainerOrigin: NSPoint {
        NSPoint(x: insets.leading, y: insets.top)
    }

    /// The width the sheet is placed across: the scroll view's, not the text
    /// view's own, which is narrower by a scroller that takes room. The sheet
    /// then sits where anything outside the editor expects it.
    private var paperWidth: CGFloat {
        enclosingScrollView?.frame.width ?? bounds.width
    }

    /// Where the sheet is drawn, in the view's coordinates: from the margin
    /// under the top to the bottom, which is the end of the text or the bottom
    /// of the scroll view, whichever is lower. Nil without paper.
    var sheetRect: NSRect? {
        guard let paper else { return nil }
        let span = paper.span(in: paperWidth)
        return NSRect(x: span.x, y: paper.margin, width: span.width, height: max(0, bounds.height - paper.margin))
    }

    /// Works out `insets` again, and gives them to the text container when
    /// they've changed. Asked for whenever the width may have: the padding and
    /// the paper are set once, but the room beside the sheet goes with the
    /// width of the editor.
    func insetsUpdate() {
        var insets = padding
        if let paper {
            let span = paper.span(in: paperWidth)
            insets.top += paper.margin
            insets.leading += span.x
            insets.trailing += max(0, bounds.width - span.x - span.width)
        }
        guard insets != self.insets else { return }
        self.insets = insets
        textContainerInset = NSSize(
            width: (insets.leading + insets.trailing) / 2,
            height: (insets.top + insets.bottom) / 2
        )
        invalidateTextContainerOrigin()
        needsDisplay = true
    }

    /// A scroller that comes or goes changes the text view's width and not the
    /// editor's, so this is the one place that hears of it.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if paper != nil { insetsUpdate() }
        vim?.caretUpdate()
    }

    override func draw(_ dirtyRect: NSRect) {
        sheetDraw(in: dirtyRect)
        super.draw(dirtyRect)
    }

    /// Whether `point`, in the view's coordinates, is on the surround: above
    /// the sheet or beside it. Never without paper.
    func isOnSurround(_ point: NSPoint) -> Bool {
        guard let sheet = sheetRect else { return false }
        return point.x < sheet.minX || point.x >= sheet.maxX || point.y < sheet.minY
    }

    /// The surround is the window's background as far as the pointer goes,
    /// though the text view is what draws there: a press on it moves the
    /// window and puts the caret nowhere.
    override func mouseDown(with event: NSEvent) {
        if isOnSurround(convert(event.locationInWindow, from: nil)) {
            window?.performDrag(with: event)
        } else {
            super.mouseDown(with: event)
        }
    }

    /// An arrow over the surround, where there is no text to point into.
    override func mouseMoved(with event: NSEvent) {
        if isOnSurround(convert(event.locationInWindow, from: nil)) {
            NSCursor.arrow.set()
        } else {
            super.mouseMoved(with: event)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOnSurround(convert(event.locationInWindow, from: nil)) {
            NSCursor.arrow.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    /// Draws the sheet and its shadow under the text. Only the stretch of the
    /// sheet near what is being drawn is filled: the sheet is as tall as the
    /// document, and a shadow is worked out for the whole of whatever casts it.
    /// The stretch reaches past `dirtyRect` by more than the shadow does, so an
    /// edge made by cutting the sheet short never shows. For the same reason
    /// the sheet is filled to past the bottom of the view, where it is cut off:
    /// it runs off the bottom, and its shadow doesn't fade on the way there.
    private func sheetDraw(in dirtyRect: NSRect) {
        guard let paper, var sheet = sheetRect else { return }
        let reach = paper.shadowBlur + abs(paper.shadowDrop) + 1
        sheet.size.height += reach
        let near = sheet.intersection(
            NSRect(x: sheet.minX, y: dirtyRect.minY - reach, width: sheet.width, height: dirtyRect.height + 2 * reach)
        )
        guard !near.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = paper.shadow
        shadow.shadowBlurRadius = paper.shadowBlur
        // A shadow's offset is in the window's terms, where up is positive.
        shadow.shadowOffset = NSSize(width: 0, height: -paper.shadowDrop)
        shadow.set()
        paper.sheet.setFill()
        near.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}
#endif
