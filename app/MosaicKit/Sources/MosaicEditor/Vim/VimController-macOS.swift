#if os(macOS)
import AppKit

/// Vim's keys in the Mac's editor: reads key presses for a `VimEngine`, makes the edits it
/// asks for in the text view, and draws the block the caret is in normal mode.
///
/// The text view hands it every key first (`PaddedTextView.keyDown`). In insert mode only
/// Escape is taken, and everything else is typed as it always was. In normal and visual mode
/// a key that would type is never typed: it is a command, or nothing.
///
/// A command's edits bypass the typing rules, which are for what a person types, and are one
/// step to undo. What is typed in insert mode joins the command that began it, so `u` takes
/// back `cw` and the word typed after it together.
@MainActor
final class VimController {
    private(set) var engine = VimEngine()
    private weak var textView: PaddedTextView?
    /// Shows the app's commands, for `:`.
    var showCommands: (() -> Void)?

    private let caret = VimCaretView()
    /// The caret's color before normal mode hid it.
    private let insertionPointColor: NSColor
    private var isApplying = false
    /// Whether the text view has the keyboard. Kept here because a text view giving the
    /// keyboard up is still its window's first responder while it is asked.
    private var isFocused = false
    /// Whether the selection was changed while something else had the keyboard, as the find
    /// bar's does when it finds a match.
    private var selectionChangedWhileAway = false
    /// Where yanks go and what `p` pastes from, and where what `*` searched for is kept for
    /// the find bar. Tests give it pasteboards of their own, to leave the person's alone.
    var pasteboard = NSPasteboard.general
    var findPasteboard = NSPasteboard(name: .find)
    private var clipboard: (changeCount: Int, text: String?) = (-1, nil)
    private var search: (changeCount: Int, text: String?) = (-1, nil)
    /// The first place the text changed since this was last cleared. Kept only while an undo
    /// or a redo is being done, to know where it put text back.
    private var changeStart: Int?
    private var isWatchingChanges = false
    private var observer: NSObjectProtocol?

    init(textView: PaddedTextView) {
        self.textView = textView
        insertionPointColor = textView.insertionPointColor
        isFocused = textView.window?.firstResponder === textView
        textView.addSubview(caret)
        observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: textView.textStorage, queue: nil
        ) { [weak self] notification in
            guard let storage = notification.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
            let location = storage.editedRange.location
            MainActor.assumeIsolated {
                guard let self, self.isWatchingChanges else { return }
                self.changeStart = min(self.changeStart ?? location, location)
            }
        }
        selectionDidChange()
    }

    /// Puts the text view back as it was without Vim's keys.
    func detach() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        insertUndo?.releaseGroup()
        caret.removeFromSuperview()
        textView?.insertionPointColor = insertionPointColor
    }

    // MARK: Keys

    private enum Translation {
        case key(VimKey)
        /// A key that types nothing and that the text view handles as ever: a function key,
        /// an arrow held with Shift.
        case passed
        /// A key that would type in normal mode and isn't a command.
        case swallowed
    }

    private func translate(_ event: NSEvent) -> Translation {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers.contains(.command) { return .passed }
        switch event.keyCode {
        case 53: return .key(.escape)
        case 36, 76: return .key(.enter)
        case 51: return .key(.backspace)
        case 117: return .key(.delete)
        case 48: return .key(.tab)
        case 123...126:
            // Shift and Option with an arrow select and move by words, as they do without Vim.
            guard modifiers.isEmpty else { return .passed }
            return .key([123: .left, 124: .right, 125: .down, 126: .up][event.keyCode] ?? .left)
        default: break
        }
        if modifiers.contains(.control) {
            guard let characters = event.charactersIgnoringModifiers?.lowercased(), characters.count == 1,
                  let character = characters.first else { return .swallowed }
            return .key(.control(character))
        }
        // As typed, so the characters a keyboard keeps behind Option are still themselves.
        guard let characters = event.characters, characters.count == 1, let character = characters.first,
              let scalar = character.unicodeScalars.first else { return .swallowed }
        // What AppKit calls the function keys: Page Up, Home, F1.
        if (0xF700...0xF8FF).contains(scalar.value) { return .passed }
        if scalar.value < 0x20 || scalar.value == 0x7F { return .swallowed }
        return .key(.character(character))
    }

    /// Reads a key press. Returns whether it was taken, and so isn't the text view's to type.
    func handle(_ event: NSEvent) -> Bool {
        guard let textView, textView.isEditable, !textView.hasMarkedText() else { return false }
        if engine.mode == .insert {
            // Nothing typed is looked at twice.
            let isControl = event.modifierFlags.intersection([.command, .option, .control]) == .control
            let character = event.charactersIgnoringModifiers
            guard event.keyCode == 53 || (isControl && (character == "[" || character == "c")) else { return false }
        }
        switch translate(event) {
        case .passed: return false
        case .swallowed: return true
        case .key(let key): return press(key)
        }
    }

    /// Gives the engine a key and does what it says. Returns whether the key was taken.
    @discardableResult
    func press(_ key: VimKey) -> Bool {
        guard let textView, let storage = textView.textStorage else { return false }
        let outcome = engine.press(key, text: storage.mutableString, selection: textView.selectedRange(), environment: environment())
        guard outcome.isHandled else { return false }
        apply(outcome)
        return true
    }

    private func environment() -> VimEnvironment {
        if pasteboard.changeCount != clipboard.changeCount {
            clipboard = (pasteboard.changeCount, pasteboard.string(forType: .string))
        }
        if findPasteboard.changeCount != search.changeCount {
            search = (findPasteboard.changeCount, findPasteboard.string(forType: .string))
        }
        var pageLines = 20
        if let textView, let visible = textView.enclosingScrollView?.contentView.bounds.height,
           let line = caretRect(at: textView.selectedRange().location)?.height, line > 0 {
            pageLines = max(2, Int(visible / line))
        }
        return VimEnvironment(clipboard: clipboard.text, search: search.text, pageLines: pageLines) { [weak self] from, delta in
            self?.displayLine(from: from, delta: delta) ?? from
        }
    }

    private func apply(_ outcome: VimOutcome) {
        guard let textView else { return }
        isApplying = true
        defer {
            isApplying = false
            caretUpdate()
        }
        // Before the command's own edits, so that they are in the step with the typing.
        if outcome.requests.contains(.insertBegan) { insertUndo?.holdGroup() }
        if !outcome.edits.isEmpty {
            textView.bypassesTypingRules = true
            for edit in outcome.edits {
                textView.insertText(edit.text, replacementRange: edit.range)
            }
            textView.bypassesTypingRules = false
        }
        var selection = outcome.selection
        var scroll: VimScroll?
        for request in outcome.requests {
            switch request {
            case .undo(let times), .redo(let times):
                guard let manager = textView.undoManager, let storage = textView.textStorage else { break }
                let isUndo: Bool = { if case .undo = request { true } else { false } }()
                // The caret goes to where the last step put text back or took it away.
                isWatchingChanges = true
                for _ in 0..<times {
                    guard isUndo ? manager.canUndo : manager.canRedo else { break }
                    changeStart = nil
                    if isUndo { manager.undo() } else { manager.redo() }
                }
                isWatchingChanges = false
                let start = NSRange(location: changeStart ?? textView.selectedRange().location, length: 0)
                changeStart = nil
                selection = engine.selectionDidChange(start, in: storage.mutableString) ?? start
            case .find:
                let sender = NSMenuItem()
                sender.tag = NSTextFinder.Action.showFindInterface.rawValue
                textView.performTextFinderAction(sender)
            case .commands:
                showCommands?()
            case .scroll(let place):
                scroll = place
            case .insertBegan:
                break
            case .insertEnded:
                insertUndo?.releaseGroup()
            }
        }
        let length = textView.textStorage?.length ?? 0
        selection.location = min(selection.location, length)
        selection.length = min(selection.length, length - selection.location)
        textView.setSelectedRange(selection)
        textView.scrollRangeToVisible(selection)
        if let scroll { self.scroll(to: scroll) }

        if let yank = outcome.yank {
            pasteboard.clearContents()
            pasteboard.setString(yank, forType: .string)
            clipboard = (pasteboard.changeCount, yank)
        }
        if let sought = outcome.search {
            findPasteboard.clearContents()
            findPasteboard.setString(sought, forType: .string)
            search = (findPasteboard.changeCount, sought)
        }
    }

    // MARK: Undo

    /// The editor's own undo history, which can keep what is typed in insert mode in one
    /// step with the command before it. A text view with some other history undoes typing as
    /// the Mac does.
    private var insertUndo: EditorUndoManager? {
        textView?.undoManager as? EditorUndoManager
    }

    // MARK: Selection and focus

    /// The selection changed. One the engine didn't make is told to it, and put right when it
    /// isn't one the mode allows.
    func selectionDidChange() {
        guard let textView, !isApplying else { return }
        defer { caretUpdate() }
        guard let storage = textView.textStorage else { return }
        if let window = textView.window, window.firstResponder !== textView {
            selectionChangedWhileAway = true
            return
        }
        guard let settled = engine.selectionDidChange(textView.selectedRange(), in: storage.mutableString) else { return }
        isApplying = true
        textView.setSelectedRange(settled)
        isApplying = false
    }

    /// The text view took the keyboard or gave it up.
    func focusDidChange(isFocused: Bool) {
        self.isFocused = isFocused
        defer { caretUpdate() }
        guard isFocused, selectionChangedWhileAway, let textView else { return }
        selectionChangedWhileAway = false
        // A match the find bar left selected is where the caret goes in normal mode.
        var selection = textView.selectedRange()
        if engine.mode == .normal { selection.length = 0 }
        if textView.selectedRange() == selection {
            selectionDidChange()
        } else {
            textView.setSelectedRange(selection)
        }
    }

    // MARK: Layout

    /// Where a character is drawn, in the text view's coordinates. An empty line and the end
    /// of the text have no character, and give a place as wide as a letter.
    private func caretRect(at location: Int) -> NSRect? {
        guard let textView, let storage = textView.textStorage, let layoutManager = textView.textLayoutManager,
              let content = layoutManager.textContentManager else { return nil }
        let text = storage.mutableString
        let location = min(max(0, location), text.length)
        var width = 0
        if location < text.length, text.character(at: location) != 0x0A {
            width = text.rangeOfComposedCharacterSequence(at: location).length
        }
        guard let start = content.location(content.documentRange.location, offsetBy: location),
              let end = content.location(start, offsetBy: width), let range = NSTextRange(location: start, end: end) else { return nil }
        var found: CGRect?
        layoutManager.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
            found = frame
            return false
        }
        guard var rect = found else { return nil }
        if rect.width < 1 {
            let font = textView.font ?? .systemFont(ofSize: NSFont.systemFontSize)
            rect.size.width = ("n" as NSString).size(withAttributes: [.font: font]).width
        }
        let origin = textView.textContainerOrigin
        return rect.offsetBy(dx: origin.x, dy: origin.y)
    }

    /// The place a number of lines below another, as the lines are laid out.
    private func displayLine(from location: Int, delta: Int) -> Int {
        guard let layoutManager = textView?.textLayoutManager, let content = layoutManager.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: location) else { return location }
        var selection = NSTextSelection(start, affinity: .downstream)
        for _ in 0..<abs(delta) {
            guard let next = layoutManager.textSelectionNavigation.destinationSelection(
                for: selection, direction: delta > 0 ? .down : .up, destination: .character, extending: false, confined: false
            ) else { break }
            selection = next
        }
        guard let place = selection.textRanges.first?.location else { return location }
        return content.offset(from: content.documentRange.location, to: place)
    }

    /// Scrolls the caret's line to the top, the middle or the bottom of what shows.
    private func scroll(to place: VimScroll) {
        guard let textView, let clip = textView.enclosingScrollView?.contentView,
              let rect = caretRect(at: textView.selectedRange().location) else { return }
        var y: CGFloat
        switch place {
        case .top: y = rect.minY
        case .center: y = rect.midY - clip.bounds.height / 2
        case .bottom: y = rect.maxY - clip.bounds.height
        }
        y = max(0, min(y, textView.frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        textView.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Puts the block where the caret is in normal mode, and hides the text view's own caret
    /// there. Called when anything that places it changes: the selection, the text, the layout,
    /// the mode, the keyboard's attention.
    func caretUpdate() {
        guard let textView else { return }
        let showsBlock = engine.mode == .normal && textView.isEditable && textView.selectedRange().length == 0
        textView.insertionPointColor = engine.mode == .insert || !textView.isEditable ? insertionPointColor : .clear
        guard showsBlock, textView.window != nil, let rect = caretRect(at: textView.selectedRange().location) else {
            caret.isHidden = true
            return
        }
        caret.frame = textView.backingAlignedRect(rect, options: .alignAllEdgesNearest)
        caret.isHollow = !isFocused
        caret.isHidden = false
    }
}

/// The block that marks the character the caret is on in normal mode. An outline while the
/// text doesn't have the keyboard.
private final class VimCaretView: NSView {
    var isHollow = false {
        didSet { if isHollow != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let color = NSColor.textColor.withAlphaComponent(0.3)
        if isHollow {
            color.setStroke()
            NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        } else {
            color.setFill()
            bounds.fill()
        }
    }
}
#endif
