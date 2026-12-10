import Foundation

/// How Vim reads a text: its lines, its words, its paragraphs and the pairs it selects between.
///
/// Places are UTF-16 offsets, as a text view counts them, and always fall at the start of a
/// character as it is seen (a letter with its accent, an emoji). A line ends at "\n", so a text
/// that ends with one has an empty last line, which is how a text view shows it.
extension NSString {

    // MARK: Characters

    func vimIsNewline(_ index: Int) -> Bool {
        index < length && character(at: index) == 0x0A
    }

    /// A space, a tab or a line's end.
    func vimIsBlank(_ index: Int) -> Bool {
        let unit = character(at: index)
        if unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D { return true }
        guard unit > 0x7F, let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// What a character is to the word motions: 0 for a blank, 1 for a letter, a digit or an
    /// underscore, and 2 for anything else. A WORD (`big`) is any run without a blank.
    func vimClass(_ index: Int, big: Bool) -> Int {
        if vimIsBlank(index) { return 0 }
        if big { return 1 }
        let unit = character(at: index)
        if unit == 0x5F { return 1 }
        // Half of a pair: an emoji, or a letter outside the first plane.
        guard let scalar = Unicode.Scalar(unit) else { return 1 }
        return CharacterSet.alphanumerics.contains(scalar) ? 1 : 2
    }

    /// The start of the character after the one at `index`. The text's length at its end.
    func vimNext(_ index: Int) -> Int {
        index >= length ? length : NSMaxRange(rangeOfComposedCharacterSequence(at: index))
    }

    /// The start of the character before `index`. Zero at the text's start.
    func vimPrevious(_ index: Int) -> Int {
        let index = min(index, length)
        return index <= 0 ? 0 : rangeOfComposedCharacterSequence(at: index - 1).location
    }

    // MARK: Lines

    func vimLineStart(_ index: Int) -> Int {
        let index = min(max(0, index), length)
        let found = range(of: "\n", options: [.backwards, .literal], range: NSRange(location: 0, length: index))
        return found.location == NSNotFound ? 0 : found.location + 1
    }

    /// Where the line's "\n" is, or the text's length on the last line.
    func vimLineEnd(_ index: Int) -> Int {
        let index = min(max(0, index), length)
        let found = range(of: "\n", options: .literal, range: NSRange(location: index, length: length - index))
        return found.location == NSNotFound ? length : found.location
    }

    /// Whether the line that starts at `lineStart` has nothing on it.
    func vimIsEmptyLine(_ lineStart: Int) -> Bool {
        lineStart >= length || character(at: lineStart) == 0x0A
    }

    /// The first character of the line that isn't a space or a tab, or the line's end.
    func vimFirstNonBlank(_ lineStart: Int) -> Int {
        var index = lineStart
        while index < length, character(at: index) == 0x20 || character(at: index) == 0x09 { index += 1 }
        return index
    }

    /// The spaces and tabs a line starts with.
    func vimIndent(_ lineStart: Int) -> String {
        substring(with: NSRange(location: lineStart, length: vimFirstNonBlank(lineStart) - lineStart))
    }

    /// Where the caret sits in normal mode for a place in the text: on a character, never past
    /// the last one of its line, and at the line's start when the line is empty.
    func vimNormalized(_ index: Int) -> Int {
        let index = min(max(0, index), length)
        let start = vimLineStart(index)
        let end = vimLineEnd(index)
        guard end > start else { return start }
        let last = vimPrevious(end)
        return index >= end ? last : rangeOfComposedCharacterSequence(at: index).location
    }

    /// How many characters come before `index` on its line.
    func vimColumn(_ index: Int) -> Int {
        var column = 0
        var at = vimLineStart(index)
        while at < index {
            at = vimNext(at)
            column += 1
        }
        return column
    }

    /// The place `column` characters into the line, or the line's end when it is shorter.
    func vimPlace(column: Int, lineStart: Int) -> Int {
        let end = vimLineEnd(lineStart)
        var at = lineStart
        var left = column
        while left > 0, at < end {
            at = vimNext(at)
            left -= 1
        }
        return at
    }

    /// The start of the line `count` lines below the one `index` is on, or above for a negative
    /// count, stopping at the first and last lines.
    func vimLineStart(_ index: Int, offsetBy count: Int) -> Int {
        var start = vimLineStart(index)
        var left = count
        while left > 0 {
            let end = vimLineEnd(start)
            guard end < length else { break }
            start = end + 1
            left -= 1
        }
        while left < 0, start > 0 {
            start = vimLineStart(start - 1)
            left += 1
        }
        return start
    }

    /// The start of line `number`, counting from 1, or of the last line when there are fewer.
    func vimLineStart(number: Int) -> Int {
        vimLineStart(0, offsetBy: max(0, number - 1))
    }

    var vimLastLineStart: Int { vimLineStart(length) }

    // MARK: Words

    /// Where `w` goes. An empty line counts as a word. With `stopsAtLineEnd`, which is how an
    /// operator's last `w` moves, it goes no further than the end of the line it is on, so `dw`
    /// on a line's last word leaves the line's end alone.
    func vimWordForward(_ index: Int, big: Bool, stopsAtLineEnd: Bool) -> Int {
        var at = index
        guard at < length else { return length }
        if !vimIsBlank(at) {
            let kind = vimClass(at, big: big)
            while at < length, vimClass(at, big: big) == kind { at = vimNext(at) }
        } else if stopsAtLineEnd, vimIsNewline(at) {
            return at
        }
        while at < length, vimIsBlank(at) {
            if vimIsNewline(at) {
                if stopsAtLineEnd { return at }
                if at != index, at == vimLineStart(at) { return at }
            }
            at += 1
        }
        return at
    }

    /// Where `b` goes.
    func vimWordBackward(_ index: Int, big: Bool) -> Int {
        guard index > 0 else { return 0 }
        var at = vimPrevious(index)
        while at > 0, vimIsBlank(at) {
            if vimIsNewline(at), at == vimLineStart(at) { return at }
            at = vimPrevious(at)
        }
        guard !vimIsBlank(at) else { return at }
        let kind = vimClass(at, big: big)
        while at > 0 {
            let before = vimPrevious(at)
            guard vimClass(before, big: big) == kind else { break }
            at = before
        }
        return at
    }

    /// Where `e` goes: the last character of the word, or of the next one when `index` is on a
    /// word's last character already. With `stays` it stays on that last character, which is
    /// how `cw` ends. Nil when there is no word further on.
    func vimWordEnd(_ index: Int, big: Bool, stays: Bool) -> Int? {
        guard index < length else { return nil }
        func isWordEnd(_ at: Int) -> Bool {
            guard !vimIsBlank(at) else { return false }
            let next = vimNext(at)
            return next >= length || vimClass(next, big: big) != vimClass(at, big: big)
        }
        var at = index
        if !(stays && isWordEnd(at)) {
            at = vimNext(at)
            while at < length, vimIsBlank(at) { at += 1 }
            guard at < length else { return nil }
        }
        while !isWordEnd(at) { at = vimNext(at) }
        return at
    }

    // MARK: Paragraphs

    /// Where `}` goes: the next empty line after the paragraph, or the text's end.
    func vimParagraphForward(_ index: Int) -> Int {
        var line = vimLineStart(index)
        while line < length, vimIsEmptyLine(line) { line += 1 }
        while line < length {
            let end = vimLineEnd(line)
            guard end < length else { return length }
            line = end + 1
            if vimIsEmptyLine(line) { return line }
        }
        return length
    }

    /// Where `{` goes: the empty line before the paragraph, or the text's start.
    func vimParagraphBackward(_ index: Int) -> Int {
        var line = vimLineStart(index)
        while line > 0, vimIsEmptyLine(line) { line = vimLineStart(line - 1) }
        while line > 0 {
            line = vimLineStart(line - 1)
            if vimIsEmptyLine(line) { return line }
        }
        return 0
    }

    // MARK: Pairs

    private static let vimBrackets: [(open: unichar, close: unichar)] = [(0x28, 0x29), (0x5B, 0x5D), (0x7B, 0x7D)]

    /// Where `%` goes: the partner of the first bracket at or after `index` on its line.
    func vimMatchingBracket(_ index: Int) -> Int? {
        let end = vimLineEnd(index)
        var at = index
        while at < end {
            let unit = character(at: at)
            for pair in Self.vimBrackets {
                if unit == pair.open { return vimClose(of: at, open: pair.open, close: pair.close) }
                if unit == pair.close { return vimOpen(of: at, open: pair.open, close: pair.close) }
            }
            at += 1
        }
        return nil
    }

    /// The closing bracket that pairs with the opening one at `index`.
    private func vimClose(of index: Int, open: unichar, close: unichar) -> Int? {
        var depth = 0
        var at = index + 1
        while at < length {
            let unit = character(at: at)
            if unit == open {
                depth += 1
            } else if unit == close {
                if depth == 0 { return at }
                depth -= 1
            }
            at += 1
        }
        return nil
    }

    /// The opening bracket that pairs with the closing one at `index`, or that is around a place
    /// between brackets.
    private func vimOpen(of index: Int, open: unichar, close: unichar) -> Int? {
        var depth = 0
        var at = index - 1
        while at >= 0 {
            let unit = character(at: at)
            if unit == close {
                depth += 1
            } else if unit == open {
                if depth == 0 { return at }
                depth -= 1
            }
            at -= 1
        }
        return nil
    }

    // MARK: Text objects

    /// The word at `index` (`iw`), or the word with the blanks after it (`aw`). A run of blanks
    /// is a word of its own. Nil on an empty line.
    func vimWordObject(_ index: Int, big: Bool, around: Bool) -> NSRange? {
        guard index < length, !vimIsNewline(index) else { return nil }
        let lineStart = vimLineStart(index)
        let lineEnd = vimLineEnd(index)
        func run(_ at: Int) -> (start: Int, end: Int) {
            let kind = vimClass(at, big: big)
            var start = at
            while start > lineStart, vimClass(vimPrevious(start), big: big) == kind { start = vimPrevious(start) }
            var end = vimNext(at)
            while end < lineEnd, vimClass(end, big: big) == kind { end = vimNext(end) }
            return (start, end)
        }
        var (start, end) = run(index)
        if around {
            if vimIsBlank(index) {
                if end < lineEnd { end = run(end).end }
            } else if end < lineEnd, vimIsBlank(end) {
                end = run(end).end
            } else if start > lineStart, vimIsBlank(vimPrevious(start)) {
                start = run(vimPrevious(start)).start
            }
        }
        return NSRange(location: start, length: end - start)
    }

    /// The paragraph at `index` (`ip`): the lines around it that are all empty, or all not. With
    /// `around` (`ap`) the run of lines of the other kind after it as well. The range is whole
    /// lines, without the last one's "\n".
    func vimParagraphObject(_ index: Int, around: Bool) -> NSRange {
        let line = vimLineStart(index)
        let isEmpty = vimIsEmptyLine(line)
        var start = line
        while start > 0 {
            let before = vimLineStart(start - 1)
            guard vimIsEmptyLine(before) == isEmpty else { break }
            start = before
        }
        func lastLine(from line: Int, isEmpty: Bool) -> Int {
            var last = line
            while true {
                let end = vimLineEnd(last)
                guard end < length, vimIsEmptyLine(end + 1) == isEmpty else { return last }
                last = end + 1
            }
        }
        var last = lastLine(from: line, isEmpty: isEmpty)
        if around {
            let end = vimLineEnd(last)
            if end < length { last = lastLine(from: end + 1, isEmpty: !isEmpty) }
        }
        return NSRange(location: start, length: vimLineEnd(last) - start)
    }

    /// What is between a pair of quotes on the line (`i"`), or the quotes with it and the
    /// blanks after them (`a"`). The pair is the one `index` is in, or the first one after it.
    func vimQuoteObject(_ index: Int, quote: unichar, around: Bool) -> NSRange? {
        let lineStart = vimLineStart(index)
        let lineEnd = vimLineEnd(index)
        var quotes: [Int] = []
        var at = lineStart
        while at < lineEnd {
            let unit = character(at: at)
            if unit == 0x5C {
                at += 2
                continue
            }
            if unit == quote { quotes.append(at) }
            at += 1
        }
        var pair: (open: Int, close: Int)?
        for first in stride(from: 0, to: quotes.count - 1, by: 2) where index <= quotes[first + 1] {
            pair = (quotes[first], quotes[first + 1])
            break
        }
        guard let pair else { return nil }
        guard around else { return NSRange(location: pair.open + 1, length: pair.close - pair.open - 1) }
        var start = pair.open
        var end = pair.close + 1
        if end < lineEnd, character(at: end) == 0x20 || character(at: end) == 0x09 {
            while end < lineEnd, character(at: end) == 0x20 || character(at: end) == 0x09 { end += 1 }
        } else {
            while start > lineStart, character(at: start - 1) == 0x20 || character(at: start - 1) == 0x09 { start -= 1 }
        }
        return NSRange(location: start, length: end - start)
    }

    /// What is between the brackets around `index` (`i(`), or the brackets with it (`a(`).
    ///
    /// When the opening bracket ends its line and the closing one starts its own, what is
    /// between them is the lines between, and `isLinewise` says so.
    func vimBracketObject(_ index: Int, open: unichar, close: unichar, around: Bool) -> (range: NSRange, isLinewise: Bool)? {
        guard length > 0 else { return nil }
        let at = min(index, length - 1)
        let unit = character(at: at)
        let opening: Int?
        if unit == open {
            opening = at
        } else if unit == close {
            opening = vimOpen(of: at, open: open, close: close)
        } else {
            opening = vimOpen(of: at + 1, open: open, close: close)
        }
        guard let opening, let closing = vimClose(of: opening, open: open, close: close) else { return nil }
        if around { return (NSRange(location: opening, length: closing + 1 - opening), false) }
        let closingLine = vimLineStart(closing)
        if vimIsNewline(opening + 1), closingLine > opening, vimFirstNonBlank(closingLine) == closing {
            let start = opening + 2
            let end = closingLine - 1
            guard end >= start else { return nil }
            return (NSRange(location: start, length: end - start), true)
        }
        return (NSRange(location: opening + 1, length: closing - opening - 1), false)
    }

    // MARK: Indenting

    /// What one step of indenting is in this text: what its first indented line starts with, a
    /// tab or a run of spaces. A tab when no line is indented.
    var vimIndentUnit: String {
        var line = 0
        while line < length {
            let unit = character(at: line)
            if unit == 0x09 { return "\t" }
            if unit == 0x20 {
                let width = vimFirstNonBlank(line) - line
                if width >= 2, !vimIsEmptyLine(vimFirstNonBlank(line)) { return String(repeating: " ", count: min(width, 8)) }
            }
            let end = vimLineEnd(line)
            guard end < length else { break }
            line = end + 1
        }
        return "\t"
    }
}
