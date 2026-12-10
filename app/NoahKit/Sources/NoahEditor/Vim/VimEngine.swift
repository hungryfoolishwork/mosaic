import Foundation

/// Which of Vim's modes the keys are read in.
public enum VimMode: Sendable, Equatable {
    /// Keys are commands, and the caret sits on a character.
    case normal
    /// Keys are typed into the text.
    case insert
    /// Keys are commands on the characters selected.
    case visual
    /// Keys are commands on the lines selected.
    case visualLine
}

/// A key as Vim hears it.
public enum VimKey: Hashable, Sendable {
    /// A character as typed, with Shift already in it: "w", "W", "$".
    case character(Character)
    /// A letter or sign held with Control, in lower case.
    case control(Character)
    case escape
    case enter
    case backspace
    /// Forward delete.
    case delete
    case tab
    case left
    case right
    case up
    case down
}

/// One replacement in the text. Edits are made in order, each in the text the one before left.
public struct VimEdit: Equatable, Sendable {
    public var range: NSRange
    public var text: String
}

/// Where `z` puts the caret's line in what shows of the text.
public enum VimScroll: Equatable, Sendable {
    case top
    case center
    case bottom
}

/// Something a key asks of whoever shows the text, which the engine can't do to a string.
public enum VimRequest: Equatable, Sendable {
    case undo(Int)
    case redo(Int)
    /// Show the way to search the text (`/`).
    case find
    /// Show the app's commands (`:`).
    case commands
    case scroll(VimScroll)
    /// Insert mode was entered by a command. What is typed until `insertEnded`, with the
    /// command's own edits, undoes as one step.
    case insertBegan
    case insertEnded
}

/// What a key did.
public struct VimOutcome: Sendable {
    /// False for a key the engine leaves alone: one typed in insert mode.
    public var isHandled = true
    public var edits: [VimEdit] = []
    /// The selection after the edits. In normal mode it is empty, at the character the caret is on.
    public var selection = NSRange(location: 0, length: 0)
    /// Text that was yanked, for the clipboard.
    public var yank: String?
    /// What `*` or `#` searched for, for whatever else searches the text.
    public var search: String?
    public var requests: [VimRequest] = []
}

/// What the engine is told of the world around the text.
public struct VimEnvironment {
    /// What is on the clipboard. `p` pastes it when it has changed since the engine last looked.
    public var clipboard: String?
    /// What was last searched for, for `n` and `N`.
    public var search: String?
    /// How many lines show at once, for the keys that move by a page.
    public var pageLines = 20
    /// The place a number of lines below another as the text is laid out, where a long line
    /// wraps into several. Above, for a negative number. Without it those keys go by whole lines.
    public var displayLine: ((_ from: Int, _ delta: Int) -> Int)?

    public init(clipboard: String? = nil, search: String? = nil, pageLines: Int = 20, displayLine: ((Int, Int) -> Int)? = nil) {
        self.clipboard = clipboard
        self.search = search
        self.pageLines = pageLines
        self.displayLine = displayLine
    }
}

/// Vim's keys as a state machine over a string: a key, the text and the selection in, and the
/// edits and the selection that key makes out. It never sees a view, which is what lets every
/// key be tested as text.
///
/// What it knows: normal, insert, visual and visual line modes; counts; the motions `h j k l`,
/// `w b e` and `W B E`, `0 ^ $ _`, `gg G`, `{ }`, `%`, `f F t T ; ,`, `+ -`, `gj gk`, the
/// page keys with Control, and `n N * #`; the operators `d c y > <` with a motion, doubled, or
/// with a text object (`iw ip i" i(` and the like); `x X D C Y s S r ~ J p P`; `u` and
/// Control-R; `.`; and `i a I A o O`. It has one register, no macros, no marks and no
/// command line.
public struct VimEngine {
    public private(set) var mode = VimMode.normal

    public init() {}

    // MARK: State

    private enum Operator: Equatable {
        case delete
        case change
        case yank
        case indent
        case outdent

        init?(_ character: Character) {
            switch character {
            case "d": self = .delete
            case "c": self = .change
            case "y": self = .yank
            case ">": self = .indent
            case "<": self = .outdent
            default: return nil
            }
        }
    }

    private struct Find: Equatable {
        var character: Character
        var isForward: Bool
        /// Stops a character short (`t`, `T`).
        var isTill: Bool
    }

    /// A key that takes the next key as its argument.
    private enum Awaiting {
        case nothing
        case g
        case z
        case find(isForward: Bool, isTill: Bool)
        case replace
        case object(around: Bool)
    }

    private struct Register {
        var text = ""
        var isLinewise = false
    }

    /// A change as it was typed, for `.` to make again.
    private struct Change {
        var keys: [VimKey]
        /// What was typed in insert mode after the keys.
        var inserted: String
    }

    private struct InsertSession {
        /// The keys that entered insert mode. Nil when they aren't a change `.` can make again.
        var keys: [VimKey]?
        /// Where the caret was when typing began, and how long the text was.
        var start: Int
        var length: Int
    }

    private enum Motion {
        case left, right, up, down, displayUp, displayDown
        case wordForward(big: Bool), wordBackward(big: Bool), wordEnd(big: Bool)
        case lineStart, firstNonBlank, lineEnd, firstNonBlankDown
        case firstLine, lastLine, lineDown, lineUp
        case paragraphForward, paragraphBackward
        case matchingBracket
        case find(Find, isRepeat: Bool)
        case page(Int), halfPage(Int)
        case search(String, isForward: Bool)
    }

    private enum Reach {
        /// Up to the place moved to, and not the character there.
        case exclusive
        /// The character moved to as well.
        case inclusive
        /// Every line from the one left to the one moved to.
        case linewise
    }

    private struct Target {
        var place: Int
        var reach: Reach
    }

    /// What a key came to.
    private enum Result {
        /// More keys are needed.
        case pending
        /// The command is over. `changed` says it is one `.` makes again.
        case done(changed: Bool)
    }

    /// The count typed so far, and the one typed before the operator.
    private var count: Int?
    private var operatorCount: Int?
    private var pendingOperator: Operator?
    private var awaiting = Awaiting.nothing
    /// The keys of the command being typed.
    private var keys: [VimKey] = []

    private var register = Register()
    /// The clipboard as it was last seen, so one that has changed since is known for new.
    private var seenClipboard: String?
    private var lastFind: Find?
    private var lastSearch: String?
    /// The column `j` and `k` keep to. Nil takes the caret's own. `.max` is the line's end.
    private var wantedColumn: Int?
    /// The two ends of the visual selection, each on a character.
    private var anchor = 0
    private var cursor = 0
    private var insertSession: InsertSession?
    private var lastChange: Change?
    private var isRepeating = false

    // MARK: Keys

    /// Reads a key.
    ///
    /// - Parameters:
    ///   - text: The text as it is. It isn't changed. The edits to make to it are in the outcome.
    ///   - selection: The selection as it is.
    public mutating func press(
        _ key: VimKey, text: NSString, selection: NSRange, environment: VimEnvironment = VimEnvironment()
    ) -> VimOutcome {
        var buffer = VimBuffer(text: text, selection: selection)
        var outcome = VimOutcome()
        if environment.clipboard != seenClipboard {
            seenClipboard = environment.clipboard
            if let clipboard = environment.clipboard, !clipboard.isEmpty {
                register = Register(text: clipboard, isLinewise: clipboard.hasSuffix("\n"))
            }
        }
        outcome.isHandled = handle(key, &buffer, environment, &outcome)
        outcome.edits = buffer.edits
        outcome.selection = buffer.selection
        if let yank = outcome.yank { seenClipboard = yank }
        return outcome
    }

    /// Tells the engine of a selection it didn't make: a click, a drag, an undo. A selection
    /// made in normal mode starts visual mode, and one that is emptied ends it.
    ///
    /// - Returns: The selection to have in its place, when it isn't one the mode allows: in
    ///   normal mode the caret is never past the last character of its line.
    public mutating func selectionDidChange(_ selection: NSRange, in text: NSString) -> NSRange? {
        guard mode != .insert else { return nil }
        var buffer = VimBuffer(text: text, selection: selection)
        sync(&buffer)
        let settled = self.selection(in: buffer)
        return settled == selection ? nil : settled
    }

    /// Leaves insert or visual mode for normal mode, as Escape does, without a key: for whoever
    /// shows the text to call when Vim's keys are turned off or the text is replaced.
    public mutating func reset() {
        clearPending()
        insertSession = nil
        mode = .normal
    }

    private mutating func handle(
        _ key: VimKey, _ buffer: inout VimBuffer, _ environment: VimEnvironment, _ outcome: inout VimOutcome
    ) -> Bool {
        let isEscape = key == .escape || key == .control("[") || key == .control("c")
        if mode == .insert {
            guard isEscape else { return false }
            leaveInsert(&buffer, &outcome)
            return true
        }
        sync(&buffer)
        defer { buffer.selection = selection(in: buffer) }
        if isEscape {
            clearPending()
            if mode != .normal {
                mode = .normal
                buffer.caret = buffer.text.vimNormalized(cursor)
            }
            return true
        }
        keys.append(key)
        let result: Result
        if case .nothing = awaiting {
            if case .character(let character) = key, character.isASCII, let digit = character.wholeNumberValue,
               digit != 0 || count != nil {
                count = min((count ?? 0) * 10 + digit, 99_999)
                return true
            }
            result = mode == .normal
                ? normal(key, &buffer, environment, &outcome)
                : visual(key, &buffer, environment, &outcome)
        } else {
            let argument = awaiting
            awaiting = .nothing
            result = self.argument(key, to: argument, &buffer, environment, &outcome)
        }
        if case .done(let changed) = result {
            if changed, !isRepeating {
                if mode == .insert {
                    insertSession?.keys = keys
                } else {
                    lastChange = Change(keys: keys, inserted: "")
                }
            }
            clearPending()
        }
        return true
    }

    private mutating func clearPending() {
        count = nil
        operatorCount = nil
        pendingOperator = nil
        awaiting = .nothing
        keys = []
    }

    /// How many times the command is to be done.
    private var times: Int { (operatorCount ?? 1) * (count ?? 1) }
    private var hasCount: Bool { operatorCount != nil || count != nil }

    /// Takes the selection as it is found. One the engine didn't make moves the caret, or
    /// starts or ends visual mode.
    private mutating func sync(_ buffer: inout VimBuffer) {
        let text = buffer.text
        let selection = buffer.selection
        switch mode {
        case .insert:
            buffer.caret = selection.location
        case .normal:
            if selection.length > 0 {
                mode = .visual
                anchor = selection.location
                cursor = text.vimPrevious(NSMaxRange(selection))
                buffer.caret = cursor
            } else {
                buffer.caret = text.vimNormalized(selection.location)
            }
        case .visual, .visualLine:
            if selection != visualRange(in: text) {
                if selection.length == 0 {
                    mode = .normal
                    buffer.caret = text.vimNormalized(selection.location)
                    return
                }
                mode = .visual
                anchor = selection.location
                cursor = text.vimPrevious(NSMaxRange(selection))
            }
            buffer.caret = cursor
        }
    }

    private func selection(in buffer: VimBuffer) -> NSRange {
        switch mode {
        case .normal, .insert: NSRange(location: buffer.caret, length: 0)
        case .visual, .visualLine: visualRange(in: buffer.text)
        }
    }

    /// What visual mode has selected: the characters from one end to the other, both
    /// included, or in visual line mode their lines whole.
    private func visualRange(in text: NSString) -> NSRange {
        let low = min(anchor, cursor, text.length)
        let high = min(max(anchor, cursor), text.length)
        if mode == .visualLine {
            let start = text.vimLineStart(low)
            let end = text.vimLineEnd(high)
            return NSRange(location: start, length: min(end + 1, text.length) - start)
        }
        return NSRange(location: low, length: text.vimNext(high) - low)
    }

    // MARK: Normal mode

    private mutating func normal(
        _ key: VimKey, _ buffer: inout VimBuffer, _ environment: VimEnvironment, _ outcome: inout VimOutcome
    ) -> Result {
        let text = buffer.text
        let caret = buffer.caret

        if let pending = pendingOperator {
            if case .character(let character) = key {
                switch character {
                case "i":
                    awaiting = .object(around: false)
                    return .pending
                case "a":
                    awaiting = .object(around: true)
                    return .pending
                case "g":
                    awaiting = .g
                    return .pending
                case "f", "F", "t", "T":
                    awaiting = .find(isForward: character == "f" || character == "t", isTill: character == "t" || character == "T")
                    return .pending
                default:
                    break
                }
                if Operator(character) == pending {
                    let last = text.vimLineStart(caret, offsetBy: times - 1)
                    let lines = NSRange(location: text.vimLineStart(caret), length: text.vimLineEnd(last) - text.vimLineStart(caret))
                    return operate(pending, on: lines, isLinewise: true, from: caret, &buffer, &outcome)
                }
            }
            guard let motion = motion(for: key, environment) else { return .done(changed: false) }
            return operate(pending, over: motion, &buffer, environment, &outcome)
        }

        if case .character(let character) = key {
            if let found = Operator(character) {
                pendingOperator = found
                operatorCount = count
                count = nil
                return .pending
            }
            switch character {
            case "g":
                awaiting = .g
                return .pending
            case "z":
                awaiting = .z
                return .pending
            case "f", "F", "t", "T":
                awaiting = .find(isForward: character == "f" || character == "t", isTill: character == "t" || character == "T")
                return .pending
            case "r":
                awaiting = .replace
                return .pending
            case "x":
                let end = text.vimPlace(column: times, lineStart: caret)
                let limit = min(end, text.vimLineEnd(caret))
                guard limit > caret else { return .done(changed: false) }
                return operate(.delete, on: NSRange(location: caret, length: limit - caret), isLinewise: false, from: caret, &buffer, &outcome)
            case "X":
                var start = caret
                let lineStart = text.vimLineStart(caret)
                for _ in 0..<times where start > lineStart { start = text.vimPrevious(start) }
                guard start < caret else { return .done(changed: false) }
                return operate(.delete, on: NSRange(location: start, length: caret - start), isLinewise: false, from: caret, &buffer, &outcome)
            case "D", "C":
                let end = text.vimLineEnd(text.vimLineStart(caret, offsetBy: times - 1))
                let range = NSRange(location: caret, length: end - caret)
                return operate(character == "D" ? .delete : .change, on: range, isLinewise: false, from: caret, &buffer, &outcome)
            case "Y", "S":
                let last = text.vimLineStart(caret, offsetBy: times - 1)
                let lines = NSRange(location: text.vimLineStart(caret), length: text.vimLineEnd(last) - text.vimLineStart(caret))
                return operate(character == "Y" ? .yank : .change, on: lines, isLinewise: true, from: caret, &buffer, &outcome)
            case "s":
                let end = min(text.vimPlace(column: times, lineStart: caret), text.vimLineEnd(caret))
                return operate(.change, on: NSRange(location: caret, length: end - caret), isLinewise: false, from: caret, &buffer, &outcome)
            case "i":
                return enterInsert(at: caret, &buffer, &outcome)
            case "a":
                return enterInsert(at: text.vimIsEmptyLine(caret) ? caret : text.vimNext(caret), &buffer, &outcome)
            case "I":
                return enterInsert(at: text.vimFirstNonBlank(text.vimLineStart(caret)), &buffer, &outcome)
            case "A":
                return enterInsert(at: text.vimLineEnd(caret), &buffer, &outcome)
            case "o":
                let end = text.vimLineEnd(caret)
                let opened = "\n" + text.vimIndent(text.vimLineStart(caret))
                buffer.replace(NSRange(location: end, length: 0), with: opened)
                return enterInsert(at: end + (opened as NSString).length, &buffer, &outcome)
            case "O":
                let start = text.vimLineStart(caret)
                let indent = text.vimIndent(start)
                buffer.replace(NSRange(location: start, length: 0), with: indent + "\n")
                return enterInsert(at: start + (indent as NSString).length, &buffer, &outcome)
            case "v", "V":
                mode = character == "v" ? .visual : .visualLine
                anchor = caret
                cursor = caret
                return .done(changed: false)
            case "p", "P":
                return paste(before: character == "P", &buffer)
            case "u":
                outcome.requests.append(.undo(times))
                return .done(changed: false)
            case ".":
                return repeatChange(&buffer, environment, &outcome)
            case "J":
                return join(lines: max(times, 2), from: caret, &buffer)
            case "~":
                let end = min(text.vimPlace(column: times, lineStart: caret), text.vimLineEnd(caret))
                guard end > caret else { return .done(changed: false) }
                toggleCase(NSRange(location: caret, length: end - caret), &buffer)
                buffer.caret = buffer.text.vimNormalized(end)
                return .done(changed: true)
            case "/", "?":
                outcome.requests.append(.find)
                return .done(changed: false)
            case ":":
                outcome.requests.append(.commands)
                return .done(changed: false)
            case "*", "#":
                guard let word = text.vimWordObject(caret, big: false, around: false), !text.vimIsBlank(caret) else {
                    return .done(changed: false)
                }
                let sought = text.substring(with: word)
                lastSearch = sought
                outcome.search = sought
                move(.search(sought, isForward: character == "*"), &buffer, environment)
                return .done(changed: false)
            default:
                break
            }
        }
        switch key {
        case .control("r"):
            outcome.requests.append(.redo(times))
            return .done(changed: false)
        case .delete:
            let end = min(text.vimPlace(column: times, lineStart: caret), text.vimLineEnd(caret))
            guard end > caret else { return .done(changed: false) }
            return operate(.delete, on: NSRange(location: caret, length: end - caret), isLinewise: false, from: caret, &buffer, &outcome)
        default:
            break
        }
        if let motion = motion(for: key, environment) {
            move(motion, &buffer, environment)
        }
        return .done(changed: false)
    }

    /// The key after `g`, `z`, `f`, `r`, or an operator's `i` or `a`.
    private mutating func argument(
        _ key: VimKey, to awaited: Awaiting, _ buffer: inout VimBuffer, _ environment: VimEnvironment,
        _ outcome: inout VimOutcome
    ) -> Result {
        let text = buffer.text
        let caret = buffer.caret
        guard case .character(let character) = key else { return .done(changed: false) }
        switch awaited {
        case .nothing:
            return .done(changed: false)
        case .g:
            let motion: Motion
            switch character {
            case "g": motion = .firstLine
            case "j": motion = .displayDown
            case "k": motion = .displayUp
            default: return .done(changed: false)
            }
            return perform(motion, &buffer, environment, &outcome)
        case .z:
            switch character {
            case "z", ".": outcome.requests.append(.scroll(.center))
            case "t": outcome.requests.append(.scroll(.top))
            case "b": outcome.requests.append(.scroll(.bottom))
            default: break
            }
            return .done(changed: false)
        case .find(let isForward, let isTill):
            let find = Find(character: character, isForward: isForward, isTill: isTill)
            lastFind = find
            return perform(.find(find, isRepeat: false), &buffer, environment, &outcome)
        case .replace:
            let end = text.vimPlace(column: times, lineStart: caret)
            guard mode == .normal else {
                let range = visualRange(in: text)
                replaceCharacters(in: range, with: character, &buffer)
                mode = .normal
                buffer.caret = buffer.text.vimNormalized(range.location)
                return .done(changed: false)
            }
            // Fewer characters than asked for is no change at all.
            guard end <= text.vimLineEnd(caret), text.vimColumn(end) - text.vimColumn(caret) == times else {
                return .done(changed: false)
            }
            replaceCharacters(in: NSRange(location: caret, length: end - caret), with: character, &buffer)
            buffer.caret = buffer.text.vimPrevious(caret + times * (String(character) as NSString).length)
            return .done(changed: true)
        case .object(let around):
            guard let object = object(character, around: around, at: caret, in: text) else { return .done(changed: false) }
            if let pending = pendingOperator {
                return operate(pending, on: object.range, isLinewise: object.isLinewise, from: caret, &buffer, &outcome)
            }
            // In visual mode the object is what is selected.
            guard object.range.length > 0 else { return .done(changed: false) }
            if object.isLinewise { mode = .visualLine }
            anchor = object.range.location
            cursor = text.vimPrevious(NSMaxRange(object.range))
            buffer.caret = cursor
            return .done(changed: false)
        }
    }

    /// Moves, or with an operator waiting, does it over the motion.
    private mutating func perform(
        _ motion: Motion, _ buffer: inout VimBuffer, _ environment: VimEnvironment, _ outcome: inout VimOutcome
    ) -> Result {
        if let pending = pendingOperator {
            return operate(pending, over: motion, &buffer, environment, &outcome)
        }
        move(motion, &buffer, environment)
        return .done(changed: false)
    }

    // MARK: Visual mode

    private mutating func visual(
        _ key: VimKey, _ buffer: inout VimBuffer, _ environment: VimEnvironment, _ outcome: inout VimOutcome
    ) -> Result {
        let text = buffer.text
        let selected = visualRange(in: text)
        let isLinewise = mode == .visualLine
        /// The lines selected, without the last one's "\n".
        var lines: NSRange {
            let start = text.vimLineStart(selected.location)
            let end = text.vimLineEnd(max(anchor, cursor))
            return NSRange(location: start, length: end - start)
        }
        /// Does an operator to what is selected and leaves visual mode.
        func apply(_ found: Operator, linewise: Bool) -> Result {
            let from = selected.location
            mode = .normal
            _ = operate(found, on: linewise ? lines : selected, isLinewise: linewise, from: from, &buffer, &outcome)
            return .done(changed: false)
        }

        if case .character(let character) = key {
            switch character {
            case "v", "V":
                let asked: VimMode = character == "v" ? .visual : .visualLine
                if mode == asked {
                    mode = .normal
                    buffer.caret = text.vimNormalized(cursor)
                } else {
                    mode = asked
                }
                return .done(changed: false)
            case "o":
                swap(&anchor, &cursor)
                buffer.caret = cursor
                return .done(changed: false)
            case "d", "x": return apply(.delete, linewise: isLinewise)
            case "D", "X": return apply(.delete, linewise: true)
            case "c", "s": return apply(.change, linewise: isLinewise)
            case "C", "S", "R": return apply(.change, linewise: true)
            case "y": return apply(.yank, linewise: isLinewise)
            case "Y": return apply(.yank, linewise: true)
            case ">": return apply(.indent, linewise: true)
            case "<": return apply(.outdent, linewise: true)
            case "i":
                awaiting = .object(around: false)
                return .pending
            case "a":
                awaiting = .object(around: true)
                return .pending
            case "g":
                awaiting = .g
                return .pending
            case "z":
                awaiting = .z
                return .pending
            case "f", "F", "t", "T":
                awaiting = .find(isForward: character == "f" || character == "t", isTill: character == "t" || character == "T")
                return .pending
            case "r":
                awaiting = .replace
                return .pending
            case "~", "u", "U":
                let range = isLinewise ? lines : selected
                switch character {
                case "u": buffer.replace(range, with: text.substring(with: range).lowercased())
                case "U": buffer.replace(range, with: text.substring(with: range).uppercased())
                default: toggleCase(range, &buffer)
                }
                mode = .normal
                buffer.caret = buffer.text.vimNormalized(range.location)
                return .done(changed: false)
            case "J":
                let first = text.vimLineStart(selected.location)
                var count = 1
                var line = first
                let last = text.vimLineStart(max(anchor, cursor))
                while line < last {
                    line = text.vimLineEnd(line) + 1
                    count += 1
                }
                mode = .normal
                _ = join(lines: max(count, 2), from: first, &buffer)
                return .done(changed: false)
            case "p", "P":
                guard !register.text.isEmpty else { return .done(changed: false) }
                let range = isLinewise ? lines : selected
                let replaced = text.substring(with: range)
                var pasted = register.text
                // Lines put in place of lines keep the "\n" that was after them.
                if isLinewise, pasted.hasSuffix("\n") { pasted.removeLast() }
                buffer.replace(range, with: pasted)
                if character == "p" {
                    register = Register(text: isLinewise ? replaced + "\n" : replaced, isLinewise: isLinewise)
                }
                mode = .normal
                buffer.caret = buffer.text.vimNormalized(range.location)
                return .done(changed: false)
            case "/", "?":
                outcome.requests.append(.find)
                return .done(changed: false)
            case ":":
                outcome.requests.append(.commands)
                return .done(changed: false)
            default:
                break
            }
        }
        if key == .delete || key == .backspace { return apply(.delete, linewise: isLinewise) }
        if let motion = motion(for: key, environment) {
            move(motion, &buffer, environment)
        }
        return .done(changed: false)
    }

    // MARK: Motions

    /// The motion a key by itself makes.
    private func motion(for key: VimKey, _ environment: VimEnvironment) -> Motion? {
        switch key {
        case .left, .backspace: return .left
        case .right: return .right
        case .up: return .up
        case .down: return .down
        case .enter: return .lineDown
        case .control("d"): return .halfPage(1)
        case .control("u"): return .halfPage(-1)
        case .control("f"): return .page(1)
        case .control("b"): return .page(-1)
        case .control("n"), .control("j"): return .down
        case .control("p"): return .up
        case .control("h"): return .left
        case .character(let character):
            switch character {
            case "h": return .left
            case "l", " ": return .right
            case "j": return .down
            case "k": return .up
            case "w": return .wordForward(big: false)
            case "W": return .wordForward(big: true)
            case "b": return .wordBackward(big: false)
            case "B": return .wordBackward(big: true)
            case "e": return .wordEnd(big: false)
            case "E": return .wordEnd(big: true)
            case "0": return .lineStart
            case "^": return .firstNonBlank
            case "$": return .lineEnd
            case "_": return .firstNonBlankDown
            case "G": return .lastLine
            case "+": return .lineDown
            case "-": return .lineUp
            case "}": return .paragraphForward
            case "{": return .paragraphBackward
            case "%": return .matchingBracket
            case ";": return lastFind.map { .find($0, isRepeat: true) }
            case ",": return lastFind.map { .find(Find(character: $0.character, isForward: !$0.isForward, isTill: $0.isTill), isRepeat: true) }
            case "n", "N":
                guard let sought = environment.search ?? lastSearch, !sought.isEmpty else { return nil }
                return .search(sought, isForward: character == "n")
            default: return nil
            }
        default:
            return nil
        }
    }

    /// Where a motion goes from `place`, done as many times as the count says. Nil when it
    /// can't move at all.
    private mutating func target(
        of motion: Motion, from place: Int, in text: NSString, _ environment: VimEnvironment, forOperator: Bool
    ) -> Target? {
        let times = self.times
        let lineStart = text.vimLineStart(place)
        let lineEnd = text.vimLineEnd(place)
        var keepsColumn = false
        defer { if !keepsColumn { wantedColumn = nil } }

        switch motion {
        case .left:
            var at = place
            for _ in 0..<times where at > lineStart { at = text.vimPrevious(at) }
            return at == place ? nil : Target(place: at, reach: .exclusive)
        case .right:
            var at = place
            for _ in 0..<times where at < lineEnd { at = text.vimNext(at) }
            // The caret can't sit past the last character. An operator reaches that far.
            if !forOperator { at = text.vimNormalized(at) }
            return at == place ? nil : Target(place: at, reach: .exclusive)
        case .up, .down:
            let isDown: Bool = { if case .down = motion { true } else { false } }()
            let line = text.vimLineStart(place, offsetBy: isDown ? times : -times)
            guard line != lineStart else { return nil }
            keepsColumn = true
            let column = wantedColumn ?? text.vimColumn(place)
            wantedColumn = column
            return Target(place: text.vimPlace(column: column, lineStart: line), reach: .linewise)
        case .displayUp, .displayDown:
            let isDown: Bool = { if case .displayDown = motion { true } else { false } }()
            guard let displayLine = environment.displayLine else {
                keepsColumn = true
                return target(of: isDown ? .down : .up, from: place, in: text, environment, forOperator: forOperator)
            }
            let at = displayLine(place, isDown ? times : -times)
            return at == place ? nil : Target(place: at, reach: .exclusive)
        case .page(let direction), .halfPage(let direction):
            let isHalf: Bool = { if case .halfPage = motion { true } else { false } }()
            let lines = max(1, isHalf ? environment.pageLines / 2 : environment.pageLines) * times * direction
            let at: Int
            if let displayLine = environment.displayLine {
                at = displayLine(place, lines)
            } else {
                at = text.vimPlace(column: text.vimColumn(place), lineStart: text.vimLineStart(place, offsetBy: lines))
            }
            return at == place ? nil : Target(place: at, reach: .linewise)
        case .wordForward(let big):
            var at = place
            for step in 0..<times {
                at = text.vimWordForward(at, big: big, stopsAtLineEnd: forOperator && step == times - 1)
            }
            return at == place ? nil : Target(place: at, reach: .exclusive)
        case .wordBackward(let big):
            var at = place
            for _ in 0..<times { at = text.vimWordBackward(at, big: big) }
            return at == place ? nil : Target(place: at, reach: .exclusive)
        case .wordEnd(let big):
            var at = place
            for _ in 0..<times {
                guard let end = text.vimWordEnd(at, big: big, stays: false) else { break }
                at = end
            }
            return at == place ? nil : Target(place: at, reach: .inclusive)
        case .lineStart:
            return Target(place: lineStart, reach: .exclusive)
        case .firstNonBlank:
            return Target(place: text.vimFirstNonBlank(lineStart), reach: .exclusive)
        case .lineEnd:
            keepsColumn = true
            wantedColumn = .max
            let end = text.vimLineEnd(text.vimLineStart(place, offsetBy: times - 1))
            // An operator takes everything to the line's end. The caret stops on the last character.
            return Target(place: forOperator ? end : text.vimNormalized(end), reach: .exclusive)
        case .firstNonBlankDown:
            let line = text.vimLineStart(place, offsetBy: times - 1)
            return Target(place: text.vimFirstNonBlank(line), reach: .linewise)
        case .firstLine, .lastLine:
            let isFirst: Bool = { if case .firstLine = motion { true } else { false } }()
            let line = hasCount ? text.vimLineStart(number: times) : isFirst ? 0 : text.vimLastLineStart
            return Target(place: text.vimFirstNonBlank(line), reach: .linewise)
        case .lineDown, .lineUp:
            let isDown: Bool = { if case .lineDown = motion { true } else { false } }()
            let line = text.vimLineStart(place, offsetBy: isDown ? times : -times)
            guard line != lineStart else { return nil }
            return Target(place: text.vimFirstNonBlank(line), reach: .linewise)
        case .paragraphForward:
            var at = place
            for _ in 0..<times { at = text.vimParagraphForward(at) }
            return at == place ? nil : Target(place: at, reach: .exclusive)
        case .paragraphBackward:
            var at = place
            for _ in 0..<times { at = text.vimParagraphBackward(at) }
            return at == place ? nil : Target(place: at, reach: .exclusive)
        case .matchingBracket:
            guard let match = text.vimMatchingBracket(place) else { return nil }
            return Target(place: match, reach: .inclusive)
        case .find(let find, let isRepeat):
            guard let unit = String(find.character).utf16.first, String(find.character).utf16.count == 1 else { return nil }
            var at = place
            for step in 0..<times {
                // A repeated `t` is already beside its character, and looks past it.
                var from = at
                if find.isTill, isRepeat, step == 0 {
                    let beside = find.isForward ? text.vimNext(at) : text.vimPrevious(at)
                    if beside < text.length, beside != at, text.character(at: beside) == unit { from = beside }
                }
                var found: Int?
                if find.isForward {
                    var look = text.vimNext(from)
                    while look < lineEnd {
                        if text.character(at: look) == unit {
                            found = look
                            break
                        }
                        look += 1
                    }
                } else {
                    var look = from - 1
                    while look >= lineStart {
                        if text.character(at: look) == unit {
                            found = look
                            break
                        }
                        look -= 1
                    }
                }
                guard let found else { return nil }
                at = found
            }
            if find.isTill { at = find.isForward ? text.vimPrevious(at) : text.vimNext(at) }
            // Found beside the caret, `t` moves nowhere, and an operator still has a character to take.
            return Target(place: at, reach: find.isForward ? .inclusive : .exclusive)
        case .search(let sought, let isForward):
            var at = place
            for _ in 0..<times {
                guard let found = Self.search(for: sought, from: at, isForward: isForward, in: text) else { return nil }
                at = found
            }
            return at == place ? nil : Target(place: at, reach: .exclusive)
        }
    }

    /// The next place `sought` is found after `place`, or before it, going round the text's ends.
    private static func search(for sought: String, from place: Int, isForward: Bool, in text: NSString) -> Int? {
        let length = text.length
        guard length > 0 else { return nil }
        if isForward {
            let after = min(place + 1, length)
            let ahead = text.range(of: sought, options: .caseInsensitive, range: NSRange(location: after, length: length - after))
            if ahead.location != NSNotFound { return ahead.location }
            let around = text.range(of: sought, options: .caseInsensitive, range: NSRange(location: 0, length: length))
            return around.location == NSNotFound ? nil : around.location
        }
        let behind = text.range(of: sought, options: [.caseInsensitive, .backwards], range: NSRange(location: 0, length: min(place + (sought as NSString).length - 1, length)))
        if behind.location != NSNotFound, behind.location < place { return behind.location }
        let around = text.range(of: sought, options: [.caseInsensitive, .backwards], range: NSRange(location: 0, length: length))
        return around.location == NSNotFound ? nil : around.location
    }

    /// Moves the caret, or in visual mode the end of the selection that moves.
    private mutating func move(_ motion: Motion, _ buffer: inout VimBuffer, _ environment: VimEnvironment) {
        guard let target = target(of: motion, from: buffer.caret, in: buffer.text, environment, forOperator: false) else { return }
        let place = buffer.text.vimNormalized(target.place)
        buffer.caret = place
        if mode != .normal { cursor = place }
    }

    // MARK: Operators

    /// Does an operator over a motion from the caret.
    private mutating func operate(
        _ found: Operator, over motion: Motion, _ buffer: inout VimBuffer, _ environment: VimEnvironment,
        _ outcome: inout VimOutcome
    ) -> Result {
        let text = buffer.text
        let caret = buffer.caret
        // `cw` on a word changes the word and leaves the blanks after it, as `ce` does.
        if found == .change, case .wordForward(let big) = motion, caret < text.length, !text.vimIsBlank(caret) {
            var at = caret
            for step in 0..<times {
                guard let end = text.vimWordEnd(at, big: big, stays: step == 0) else { break }
                at = end
            }
            let end = text.vimNext(at)
            return operate(found, on: NSRange(location: caret, length: end - caret), isLinewise: false, from: caret, &buffer, &outcome)
        }
        guard let target = target(of: motion, from: caret, in: text, environment, forOperator: true) else {
            return .done(changed: false)
        }
        var low = min(caret, target.place)
        var high = max(caret, target.place)
        switch target.reach {
        case .linewise:
            low = text.vimLineStart(low)
            high = text.vimLineEnd(high)
            return operate(found, on: NSRange(location: low, length: high - low), isLinewise: true, from: caret, &buffer, &outcome)
        case .inclusive:
            if high < text.length, !text.vimIsNewline(high) { high = text.vimNext(high) }
        case .exclusive:
            // A motion that ends at the start of a later line stops at the end of the line before.
            // When it also began at the start of its line, it is those lines whole.
            if high > low, high == text.vimLineStart(high), text.vimLineStart(low) < high {
                let isWhole = low <= text.vimFirstNonBlank(text.vimLineStart(low))
                high -= 1
                if isWhole {
                    low = text.vimLineStart(low)
                    return operate(found, on: NSRange(location: low, length: high - low), isLinewise: true, from: caret, &buffer, &outcome)
                }
            }
        }
        return operate(found, on: NSRange(location: low, length: high - low), isLinewise: false, from: caret, &buffer, &outcome)
    }

    /// Does an operator to a range. A linewise range is whole lines, without the last one's "\n".
    private mutating func operate(
        _ found: Operator, on range: NSRange, isLinewise: Bool, from caret: Int, _ buffer: inout VimBuffer,
        _ outcome: inout VimOutcome
    ) -> Result {
        let text = buffer.text
        let taken = text.substring(with: range)
        switch found {
        case .yank:
            register = Register(text: isLinewise ? taken + "\n" : taken, isLinewise: isLinewise)
            outcome.yank = register.text
            if isLinewise {
                // The caret keeps its line unless the lines yanked start above it.
                if range.location < text.vimLineStart(caret) {
                    buffer.caret = text.vimNormalized(text.vimPlace(column: text.vimColumn(caret), lineStart: range.location))
                }
            } else {
                buffer.caret = text.vimNormalized(range.location)
            }
            return .done(changed: false)
        case .delete:
            guard isLinewise || range.length > 0 else { return .done(changed: false) }
            register = Register(text: isLinewise ? taken + "\n" : taken, isLinewise: isLinewise)
            if isLinewise {
                // The lines go with a "\n": the one after them, or on the last line the one before.
                var removed = range
                if NSMaxRange(range) < text.length {
                    removed.length += 1
                } else if range.location > 0 {
                    removed.location -= 1
                    removed.length += 1
                }
                buffer.replace(removed, with: "")
                let line = buffer.text.vimLineStart(min(range.location, buffer.text.length))
                buffer.caret = buffer.text.vimNormalized(buffer.text.vimFirstNonBlank(line))
            } else {
                buffer.replace(range, with: "")
                buffer.caret = buffer.text.vimNormalized(range.location)
            }
            return .done(changed: true)
        case .change:
            register = Register(text: isLinewise ? taken + "\n" : taken, isLinewise: isLinewise)
            if isLinewise {
                // The lines become one empty line that keeps the first one's indent.
                let indent = text.vimIndent(range.location)
                buffer.replace(range, with: indent)
                return enterInsert(at: range.location + (indent as NSString).length, &buffer, &outcome)
            }
            if range.length > 0 { buffer.replace(range, with: "") }
            return enterInsert(at: range.location, &buffer, &outcome)
        case .indent, .outdent:
            let unit = text.vimIndentUnit
            var line = text.vimLineStart(range.location)
            var end = NSMaxRange(range)
            while line <= end {
                if !buffer.text.vimIsEmptyLine(line) {
                    if found == .indent {
                        buffer.replace(NSRange(location: line, length: 0), with: unit)
                        end += (unit as NSString).length
                    } else {
                        let removed = Self.outdent(buffer.text, at: line, unit: unit)
                        if removed > 0 {
                            buffer.replace(NSRange(location: line, length: removed), with: "")
                            end -= removed
                        }
                    }
                }
                let lineEnd = buffer.text.vimLineEnd(line)
                guard lineEnd < buffer.text.length else { break }
                line = lineEnd + 1
            }
            let first = buffer.text.vimLineStart(min(range.location, buffer.text.length))
            buffer.caret = buffer.text.vimNormalized(buffer.text.vimFirstNonBlank(first))
            return .done(changed: true)
        }
    }

    /// How much of the start of a line one step of outdenting takes away.
    private static func outdent(_ text: NSString, at line: Int, unit: String) -> Int {
        guard line < text.length else { return 0 }
        if text.character(at: line) == 0x09 { return 1 }
        let width = unit == "\t" ? 4 : (unit as NSString).length
        var removed = 0
        while removed < width, line + removed < text.length, text.character(at: line + removed) == 0x20 { removed += 1 }
        return removed
    }

    // MARK: Text objects

    private func object(_ character: Character, around: Bool, at caret: Int, in text: NSString) -> (range: NSRange, isLinewise: Bool)? {
        switch character {
        case "w": return text.vimWordObject(caret, big: false, around: around).map { ($0, false) }
        case "W": return text.vimWordObject(caret, big: true, around: around).map { ($0, false) }
        case "p": return (text.vimParagraphObject(caret, around: around), true)
        case "\"", "'", "`":
            guard let unit = String(character).utf16.first else { return nil }
            return text.vimQuoteObject(caret, quote: unit, around: around).map { ($0, false) }
        case "(", ")", "b": return text.vimBracketObject(caret, open: 0x28, close: 0x29, around: around)
        case "[", "]": return text.vimBracketObject(caret, open: 0x5B, close: 0x5D, around: around)
        case "{", "}", "B": return text.vimBracketObject(caret, open: 0x7B, close: 0x7D, around: around)
        case "<", ">": return text.vimBracketObject(caret, open: 0x3C, close: 0x3E, around: around)
        default: return nil
        }
    }

    // MARK: Changes

    private mutating func paste(before: Bool, _ buffer: inout VimBuffer) -> Result {
        guard !register.text.isEmpty else { return .done(changed: false) }
        let text = buffer.text
        let caret = buffer.caret
        let pasted = String(repeating: register.text, count: times)
        let length = (pasted as NSString).length
        if register.isLinewise {
            if before {
                let start = text.vimLineStart(caret)
                buffer.replace(NSRange(location: start, length: 0), with: pasted)
                buffer.caret = buffer.text.vimFirstNonBlank(start)
            } else {
                let end = text.vimLineEnd(caret)
                if end < text.length {
                    buffer.replace(NSRange(location: end + 1, length: 0), with: pasted)
                } else {
                    // After a last line with no "\n", the "\n" goes in front of the lines.
                    buffer.replace(NSRange(location: end, length: 0), with: "\n" + String(pasted.dropLast()))
                }
                buffer.caret = buffer.text.vimFirstNonBlank(end + 1)
            }
        } else {
            let at = before || text.vimIsEmptyLine(caret) ? caret : text.vimNext(caret)
            buffer.replace(NSRange(location: at, length: 0), with: pasted)
            // On the last character put in, or where a text of several lines starts.
            buffer.caret = pasted.contains("\n") ? at : buffer.text.vimPrevious(at + length)
        }
        buffer.caret = buffer.text.vimNormalized(buffer.caret)
        return .done(changed: true)
    }

    /// Joins lines into one, with a space where each "\n" was.
    private mutating func join(lines: Int, from place: Int, _ buffer: inout VimBuffer) -> Result {
        var changed = false
        for _ in 1..<lines {
            let text = buffer.text
            let end = text.vimLineEnd(place)
            guard end < text.length else { break }
            let next = text.vimFirstNonBlank(end + 1)
            var start = end
            while start > text.vimLineStart(place), text.character(at: start - 1) == 0x20 || text.character(at: start - 1) == 0x09 {
                start -= 1
            }
            let isBare = start == text.vimLineStart(place) || text.vimIsEmptyLine(next) || (next < text.length && text.character(at: next) == 0x29)
            buffer.replace(NSRange(location: start, length: next - start), with: isBare ? "" : " ")
            buffer.caret = buffer.text.vimNormalized(start)
            changed = true
        }
        return .done(changed: changed)
    }

    private func toggleCase(_ range: NSRange, _ buffer: inout VimBuffer) {
        let toggled = String(buffer.text.substring(with: range).map { character -> Character in
            let upper = character.uppercased()
            let lower = character.lowercased()
            if String(character) != upper, upper.count == 1 { return Character(upper) }
            if String(character) != lower, lower.count == 1 { return Character(lower) }
            return character
        })
        buffer.replace(range, with: toggled)
    }

    /// Makes every character in a range `character`, leaving the line ends where they are.
    private func replaceCharacters(in range: NSRange, with character: Character, _ buffer: inout VimBuffer) {
        let replaced = String(buffer.text.substring(with: range).map { $0 == "\n" ? "\n" : character })
        buffer.replace(range, with: replaced)
    }

    /// Makes the last change again (`.`). A count takes the place of the one it was made with.
    private mutating func repeatChange(
        _ buffer: inout VimBuffer, _ environment: VimEnvironment, _ outcome: inout VimOutcome
    ) -> Result {
        guard let change = lastChange, !isRepeating else { return .done(changed: false) }
        var replayed = change.keys
        if let count {
            while case .character(let character)? = replayed.first, character.isASCII, character.isNumber { replayed.removeFirst() }
            replayed.insert(contentsOf: String(count).map { VimKey.character($0) }, at: 0)
        }
        clearPending()
        isRepeating = true
        defer { isRepeating = false }
        for key in replayed {
            buffer.selection = selection(in: buffer)
            _ = handle(key, &buffer, environment, &outcome)
        }
        if mode == .insert {
            if !change.inserted.isEmpty {
                buffer.replace(NSRange(location: buffer.caret, length: 0), with: change.inserted)
                buffer.caret += (change.inserted as NSString).length
            }
            insertSession = nil
            mode = .normal
            let caret = buffer.caret
            buffer.caret = caret > buffer.text.vimLineStart(caret) ? buffer.text.vimPrevious(caret) : caret
        }
        return .done(changed: false)
    }

    // MARK: Insert mode

    private mutating func enterInsert(at place: Int, _ buffer: inout VimBuffer, _ outcome: inout VimOutcome) -> Result {
        buffer.caret = place
        let wasVisual = mode == .visual || mode == .visualLine
        mode = .insert
        insertSession = InsertSession(keys: nil, start: place, length: buffer.text.length)
        if !isRepeating { outcome.requests.append(.insertBegan) }
        return .done(changed: !wasVisual)
    }

    /// Escape in insert mode: back to normal mode, with the caret on the character before it.
    private mutating func leaveInsert(_ buffer: inout VimBuffer, _ outcome: inout VimOutcome) {
        let text = buffer.text
        let caret = min(buffer.selection.location, text.length)
        if let session = insertSession, let keys = session.keys {
            // What was typed is known when the caret only went forward from where typing began.
            var inserted = ""
            if caret >= session.start, text.length - session.length == caret - session.start {
                inserted = text.substring(with: NSRange(location: session.start, length: caret - session.start))
            }
            lastChange = Change(keys: keys, inserted: inserted)
        }
        insertSession = nil
        mode = .normal
        clearPending()
        buffer.caret = caret > text.vimLineStart(caret) ? text.vimPrevious(caret) : caret
        buffer.selection = NSRange(location: buffer.caret, length: 0)
        outcome.requests.append(.insertEnded)
    }
}

/// The text a key is read against, and the edits made to it so far.
struct VimBuffer {
    private(set) var text: NSString
    var selection: NSRange
    /// The character the caret is on, or in insert mode the place it is before.
    var caret = 0
    private(set) var edits: [VimEdit] = []
    private var changed: NSMutableString?

    init(text: NSString, selection: NSRange) {
        self.text = text
        self.selection = selection
    }

    /// The text is copied the first time it is changed, so the one handed in never is.
    mutating func replace(_ range: NSRange, with string: String) {
        let changed = self.changed ?? NSMutableString(string: text)
        self.changed = changed
        changed.replaceCharacters(in: range, with: string)
        text = changed
        edits.append(VimEdit(range: range, text: string))
    }
}
