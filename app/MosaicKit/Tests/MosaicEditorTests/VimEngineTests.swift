import Foundation
import Testing
@testable import MosaicEditor

/// A text with Vim's keys typed at it, standing in for the text view: it makes the engine's
/// edits, and types the keys the engine leaves alone in insert mode.
private struct Vim {
    var engine = VimEngine()
    let text: NSMutableString
    var selection: NSRange
    var environment = VimEnvironment()
    var yanks: [String] = []
    var searches: [String] = []
    var requests: [VimRequest] = []

    /// `fixture` has "|" where the caret is: before the character it is on in normal mode.
    init(_ fixture: String) {
        let caret = (fixture as NSString).range(of: "|").location
        text = NSMutableString(string: fixture)
        text.deleteCharacters(in: NSRange(location: caret, length: 1))
        selection = NSRange(location: caret, length: 0)
    }

    /// Types keys: each character is a key, and "<esc>", "<cr>", "<bs>", "<del>" and "<c-r>"
    /// (Control with a letter) are the keys with names.
    mutating func type(_ keys: String) {
        var rest = Substring(keys)
        while let first = rest.first {
            var key = VimKey.character(first)
            var taken = 1
            if first == "<", let close = rest.firstIndex(of: ">") {
                let name = rest[rest.index(after: rest.startIndex)..<close]
                var named: VimKey?
                switch name {
                case "esc": named = .escape
                case "cr": named = .enter
                case "bs": named = .backspace
                case "del": named = .delete
                default:
                    if name.count == 3, name.hasPrefix("c-"), let letter = name.last { named = .control(letter) }
                }
                if let named {
                    key = named
                    taken = name.count + 2
                }
            }
            rest = rest.dropFirst(taken)
            press(key)
        }
    }

    mutating func press(_ key: VimKey) {
        let outcome = engine.press(key, text: text.copy() as! NSString, selection: selection, environment: environment)
        guard outcome.isHandled else {
            // As a text view types it.
            let typed: String
            switch key {
            case .character(let character): typed = String(character)
            case .enter: typed = "\n"
            default: return
            }
            text.replaceCharacters(in: selection, with: typed)
            selection = NSRange(location: selection.location + (typed as NSString).length, length: 0)
            return
        }
        for edit in outcome.edits {
            text.replaceCharacters(in: edit.range, with: edit.text)
        }
        #expect(NSMaxRange(outcome.selection) <= text.length, "The selection is in the text")
        selection = outcome.selection
        if let yank = outcome.yank {
            yanks.append(yank)
            if environment.clipboard != nil { environment.clipboard = yank }
        }
        if let search = outcome.search { searches.append(search) }
        requests += outcome.requests
    }

    /// The text with "|" at the caret, or with "[" and "]" around what is selected.
    var shown: String {
        let shown = NSMutableString(string: text)
        if selection.length > 0 {
            shown.insert("]", at: NSMaxRange(selection))
            shown.insert("[", at: selection.location)
        } else {
            shown.insert("|", at: selection.location)
        }
        return shown as String
    }
}

/// The text after `keys` are typed at `fixture`.
private func vim(_ fixture: String, _ keys: String) -> String {
    var session = Vim(fixture)
    session.type(keys)
    return session.shown
}

@Suite struct VimMotionTests {

    @Test func theCaretMovesByCharactersAndStaysOnTheLine() {
        #expect(vim("|foo bar", "l") == "f|oo bar")
        #expect(vim("|foo bar", "3l") == "foo| bar")
        #expect(vim("fo|o", "l") == "fo|o", "Never past the last character")
        #expect(vim("foo\nb|ar", "5h") == "foo\n|bar", "Nor onto the line before")
        #expect(vim("fo|o", "h") == "f|oo")
        #expect(vim("|foo", " ") == "f|oo")
        #expect(vim("fo|o", "<bs>") == "f|oo")
    }

    @Test func wordsAreRunsOfLettersOrOfPunctuation() {
        #expect(vim("|foo bar baz", "w") == "foo |bar baz")
        #expect(vim("|foo bar baz", "2w") == "foo bar |baz")
        #expect(vim("foo bar |baz", "w") == "foo bar ba|z", "The last word has nowhere further to go")
        #expect(vim("|foo.bar baz", "w") == "foo|.bar baz")
        #expect(vim("|foo.bar baz", "W") == "foo.bar |baz")
        #expect(vim("|foo_bar baz", "w") == "foo_bar |baz")
        #expect(vim("foo |bar", "b") == "|foo bar")
        #expect(vim("foo.ba|r", "b") == "foo.|bar")
        #expect(vim("foo.ba|r", "B") == "|foo.bar")
        #expect(vim("|foo bar", "e") == "fo|o bar")
        #expect(vim("fo|o bar", "e") == "foo ba|r")
        #expect(vim("|foo.bar baz", "E") == "foo.ba|r baz")
    }

    @Test func anEmptyLineIsAWord() {
        #expect(vim("|foo\n\nbar", "w") == "foo\n|\nbar")
        #expect(vim("foo\n|\nbar", "w") == "foo\n\n|bar")
        #expect(vim("foo\n\n|bar", "b") == "foo\n|\nbar")
        #expect(vim("foo\n|\nbar", "b") == "|foo\n\nbar")
        #expect(vim("|foo\n  bar", "w") == "foo\n  |bar", "The next line's indent is passed over")
        #expect(vim("|foo\n\nbar", "e") == "fo|o\n\nbar")
        #expect(vim("fo|o\n\nbar", "e") == "foo\n\nba|r", "The end of a word is never an empty line")
    }

    @Test func theLineHasAStartAFirstCharacterAndAnEnd() {
        #expect(vim("  ab|c def", "0") == "|  abc def")
        #expect(vim("  abc d|ef", "^") == "  |abc def")
        #expect(vim("|abc def", "$") == "abc de|f")
        #expect(vim("|abc\ndef", "2$") == "abc\nde|f")
        #expect(vim("a\n  |b\n  c", "+") == "a\n  b\n  |c")
        #expect(vim("  a\n  |b", "-") == "  |a\n  b")
        #expect(vim("  a\n  |b", "<cr>") == "  a\n  |b", "There is no line below")
    }

    @Test func goingUpAndDownKeepsTheColumnItStartedIn() {
        #expect(vim("abc|def\nab\nabcdef", "j") == "abcdef\na|b\nabcdef")
        #expect(vim("abc|def\nab\nabcdef", "jj") == "abcdef\nab\nabc|def")
        #expect(vim("abcdef\nab\nabc|def", "kk") == "abc|def\nab\nabcdef")
        #expect(vim("|abcdef\nab\nabcdef", "$jj") == "abcdef\nab\nabcde|f", "From the end of a line, to the end of each")
        #expect(vim("abc|def\n\nabcdef", "j") == "abcdef\n|\nabcdef")
        #expect(vim("ab|c\nabc", "5j") == "abc\nab|c", "As far as there are lines")
        #expect(vim("ab|c", "j") == "ab|c")
        #expect(vim("abc\nab|c", "gk") == "ab|c\nabc", "Without a layout, a line shown is a whole line")
    }

    @Test func aLineIsGoneToByNumber() {
        #expect(vim("a\nb\n  |c", "gg") == "|a\nb\n  c")
        #expect(vim("|a\nb\n  c", "G") == "a\nb\n  |c")
        #expect(vim("|a\nb\nc", "2G") == "a\n|b\nc")
        #expect(vim("|a\nb\nc", "3gg") == "a\nb\n|c")
        #expect(vim("|a\nb\nc", "9G") == "a\nb\n|c")
        #expect(vim("|a\nb\n", "G") == "a\nb\n|", "A text that ends with a line end has an empty last line")
    }

    @Test func paragraphsEndAtEmptyLines() {
        #expect(vim("|a\nb\n\nc\nd", "}") == "a\nb\n|\nc\nd")
        #expect(vim("a\nb\n|\nc\nd", "}") == "a\nb\n\nc\n|d")
        #expect(vim("a\nb\n\nc\n|d", "{") == "a\nb\n|\nc\nd")
        #expect(vim("a\nb\n|\nc\nd", "{") == "|a\nb\n\nc\nd")
        #expect(vim("|a\n\n\nb\n\nc", "2}") == "a\n\n\nb\n|\nc")
    }

    @Test func aBracketGoesToItsPartner() {
        #expect(vim("|(a [b] c)", "%") == "(a [b] c|)")
        #expect(vim("(a [b] c|)", "%") == "|(a [b] c)")
        #expect(vim("(a |[b] c)", "%") == "(a [b|] c)")
        #expect(vim("|f {\n  (x)\n}", "%") == "f {\n  (x)\n|}", "The first bracket on the line, from before it")
        #expect(vim("|abc", "%") == "|abc")
    }

    @Test func aCharacterIsFoundOnTheLine() {
        #expect(vim("|a,b,c", "f,") == "a|,b,c")
        #expect(vim("|a,b,c", "2f,") == "a,b|,c")
        #expect(vim("|a,b,c", "f,;") == "a,b|,c")
        #expect(vim("|a,b,c", "f,;,") == "a|,b,c")
        #expect(vim("a,b,|c", "F,") == "a,b|,c")
        #expect(vim("|abc,d", "t,") == "ab|c,d")
        #expect(vim("|abc,d,e", "t,;") == "abc,|d,e", "Again from beside the character, it goes on to the next")
        #expect(vim("ab|c,d", "t,") == "ab|c,d", "Typed afresh from beside it, it has nowhere to go")
        #expect(vim("a,bc|d", "T,") == "a,|bcd")
        #expect(vim("|abc\n,", "f,") == "|abc\n,", "Not on another line")
    }

    @Test func theSearchGoesRoundTheText() {
        var session = Vim("|foo bar Foo")
        session.type("*")
        #expect(session.shown == "foo bar |Foo")
        #expect(session.searches == ["foo"])
        session.type("n")
        #expect(session.shown == "|foo bar Foo")
        session.type("N")
        #expect(session.shown == "foo bar |Foo")
        session.type("#")
        #expect(session.shown == "|foo bar Foo")

        // What was searched for somewhere else, such as a find bar.
        var other = Vim("|one two one")
        other.environment.search = "two"
        other.type("n")
        #expect(other.shown == "one |two one")
        other.type("n")
        #expect(other.shown == "one |two one", "The only one there is")
    }

    @Test func pagesGoByTheLinesThatShow() {
        let lines = (1...40).map(String.init).joined(separator: "\n")
        var session = Vim("|" + lines)
        session.environment.pageLines = 10
        session.type("<c-d>")
        #expect(session.selection.location == (lines as NSString).range(of: "\n6\n").location + 1)
        session.type("<c-f>")
        #expect(session.selection.location == (lines as NSString).range(of: "\n16\n").location + 1)
        session.type("<c-b><c-u>")
        #expect(session.selection.location == 0)
    }

    @Test func charactersAreWholeHoweverTheyAreStored() {
        #expect(vim("|e\u{301}😀x", "l") == "e\u{301}|😀x")
        #expect(vim("|e\u{301}😀x", "ll") == "e\u{301}😀|x")
        #expect(vim("e\u{301}|😀x", "x") == "e\u{301}|x")
        #expect(vim("e\u{301}😀|x", "h") == "e\u{301}|😀x")
    }
}

@Suite struct VimOperatorTests {

    @Test func deleteTakesWhatAMotionPassesOver() {
        #expect(vim("|foo bar", "dw") == "|bar")
        #expect(vim("foo |bar", "dw") == "foo| ")
        #expect(vim("foo |bar\nbaz", "dw") == "foo| \nbaz", "The last word of a line goes without the line's end")
        #expect(vim("|foo bar baz", "d2w") == "|baz")
        #expect(vim("|foo bar baz", "2dw") == "|baz")
        #expect(vim("foo |bar baz", "de") == "foo | baz")
        #expect(vim("foo ba|r baz", "db") == "foo |r baz")
        #expect(vim("foo |bar baz", "d$") == "foo| ")
        #expect(vim("foo |bar baz", "D") == "foo| ")
        #expect(vim("foo |bar baz", "d0") == "|bar baz")
        #expect(vim("|a,b,c", "df,") == "|b,c")
        #expect(vim("|a,b,c", "dt,") == "|,b,c")
        #expect(vim("x|(a b)y", "d%") == "x|y")
        #expect(vim("fo|o", "dl") == "f|o")
        #expect(vim("fo|o", "dh") == "f|o")
        #expect(vim("foo\n|\nbar", "dw") == "foo\n|\nbar", "An empty line has no word to delete")
    }

    @Test func deleteTakesWholeLines() {
        #expect(vim("a\n|b\nc", "dd") == "a\n|c")
        #expect(vim("a\nb\n|c", "dd") == "a\n|b", "The last line goes with the line end before it")
        #expect(vim("|a\nb\nc", "2dd") == "|c")
        #expect(vim("|a\nb\nc", "d2d") == "|c")
        #expect(vim("|only", "dd") == "|")
        #expect(vim("a\n|b\nc\nd", "dj") == "a\n|d")
        #expect(vim("a\nb\n|c\nd", "dk") == "a\n|d")
        #expect(vim("a\n|b\nc", "dG") == "|a")
        #expect(vim("a\n|b\nc", "dgg") == "|c")
        #expect(vim("a\n  b\n|c", "dk") == "|a", "The caret lands on the first character of the line that is left")
    }

    @Test func aMotionToTheStartOfALaterLineStopsAtTheEndOfTheOneBefore() {
        #expect(vim("|a\nb\n\nc", "d}") == "|\nc", "From a line's start, the lines go whole")
        #expect(vim("a |b\nc\n\nd", "d}") == "a| \n\nd")
    }

    @Test func changeDeletesAndThenTypes() {
        #expect(vim("foo |bar baz", "cwX<esc>") == "foo |X baz", "The blanks after the word are kept")
        #expect(vim("fo|o bar", "cwX<esc>") == "fo|X bar")
        #expect(vim("fo|o bar", "c2wX<esc>") == "fo|X")
        #expect(vim("foo|  bar", "cwX<esc>") == "foo|Xbar", "On blanks, the blanks are what is changed")
        #expect(vim("foo |bar baz", "CX<esc>") == "foo |X")
        #expect(vim("foo |bar baz", "c$X<esc>") == "foo |X")
        #expect(vim("a\n  f|oo\nb", "ccX<esc>") == "a\n  |X\nb", "The line keeps its indent")
        #expect(vim("a\n  f|oo\nb", "SX<esc>") == "a\n  |X\nb")
        #expect(vim("|a\nb\nc", "2ccX<esc>") == "|X\nc")
        #expect(vim("a|bc", "sX<esc>") == "a|Xc")
        #expect(vim("|abc", "2sX<esc>") == "|Xc")
    }

    @Test func yankKeepsTheTextAndPasteGivesItBack() {
        var session = Vim("|foo bar")
        session.type("yw")
        #expect(session.shown == "|foo bar")
        #expect(session.yanks == ["foo "])
        session.type("P")
        #expect(session.shown == "foo| foo bar")

        #expect(vim("foo |bar", "yiwp") == "foo bba|rar")
        #expect(vim("foo b|ar", "yiw") == "foo |bar", "The caret goes to the start of what was yanked")
        #expect(vim("a\n|b", "yyp") == "a\nb\n|b")
        #expect(vim("a\n|b", "Yp") == "a\nb\n|b")
        #expect(vim("a\n|b", "yyP") == "a\n|b\nb")
        #expect(vim("|a\nb", "yy2p") == "a\n|a\na\nb")
        #expect(vim("|a\nb", "ddp") == "b\n|a")
        #expect(vim("|ab", "xp") == "b|a")
        #expect(vim("a\n|b\nc", "yk") == "|a\nb\nc")
        #expect(vim("|a\nb\nc", "yjGp") == "a\nb\nc\n|a\nb", "Lines pasted after a last line that has no line end")
    }

    @Test func theClipboardIsPastedWhenItHasChanged() {
        var session = Vim("|ab")
        session.environment.clipboard = "xyz"
        session.type("p")
        #expect(session.shown == "axy|zb")

        // A delete is kept for `p` and is not put on the clipboard.
        var other = Vim("|ab")
        other.environment.clipboard = "xyz"
        other.type("xp")
        #expect(other.shown == "b|a")
        #expect(other.yanks.isEmpty)
        // Something copied since then is the newer of the two.
        other.environment.clipboard = "new"
        other.type("p")
        #expect(other.shown == "bane|w")

        // Text that ends with a line end is lines.
        var lines = Vim("|a")
        lines.environment.clipboard = "line\n"
        lines.type("p")
        #expect(lines.shown == "a\n|line")
    }

    @Test func smallChangesHaveKeysOfTheirOwn() {
        #expect(vim("|abc", "x") == "|bc")
        #expect(vim("ab|c", "x") == "a|b")
        #expect(vim("|abcd", "3x") == "|d")
        #expect(vim("ab|c", "9x") == "a|b")
        #expect(vim("|abc", "<del>") == "|bc")
        #expect(vim("ab|c", "X") == "a|c")
        #expect(vim("|abc", "X") == "|abc")
        #expect(vim("|abc", "rx") == "|xbc")
        #expect(vim("|abc", "2rx") == "x|xc")
        #expect(vim("|abc", "5rx") == "|abc", "Too few characters to replace, so none are")
        #expect(vim("|abc", "~") == "A|bc")
        #expect(vim("|aBc", "3~") == "Ab|C")
        #expect(vim("|foo\n  bar", "J") == "foo| bar")
        #expect(vim("|a\nb\nc", "3J") == "a b| c")
        #expect(vim("|a\n\nb", "J") == "|a\nb")
        #expect(vim("|a", "J") == "|a")
    }

    @Test func linesAreIndentedByWhatTheTextIndentsWith() {
        #expect(vim("|a\nb", ">>") == "\t|a\nb")
        #expect(vim("|a\nb", ">j") == "\t|a\n\tb")
        #expect(vim("\t|a", "<<") == "|a")
        #expect(vim("x\n  y\n|z", ">>") == "x\n  y\n  |z", "Two spaces, as the line above")
        #expect(vim("x\n    y\n      |z", "<<") == "x\n    y\n  |z")
        #expect(vim("|a\n\nb", "3>>") == "\t|a\n\n\tb", "An empty line gets nothing")
    }

    @Test func wordsAreObjects() {
        #expect(vim("foo b|ar baz", "diw") == "foo | baz")
        #expect(vim("foo b|ar baz", "daw") == "foo |baz")
        #expect(vim("foo ba|r", "daw") == "fo|o", "With no blanks after the word, the ones before go")
        #expect(vim("foo|  bar", "diw") == "foo|bar")
        #expect(vim("foo.b|ar.baz", "diw") == "foo.|.baz")
        #expect(vim("foo.b|ar.baz qux", "diW") == "| qux")
        #expect(vim("foo b|ar baz", "ciwX<esc>") == "foo |X baz")
    }

    @Test func quotesAndBracketsAreObjects() {
        #expect(vim("say \"he|llo\" now", "di\"") == "say \"|\" now")
        #expect(vim("say \"he|llo\" now", "ci\"X<esc>") == "say \"|X\" now")
        #expect(vim("say \"he|llo\" now", "da\"") == "say |now")
        #expect(vim("|say \"hello\"", "ci\"X<esc>") == "say \"|X\"", "The first pair after the caret")
        #expect(vim("a \"\" |b", "di\"") == "a \"\" |b", "There is none after it")
        #expect(vim("x = '|'", "ci'X<esc>") == "x = '|X'", "An empty pair can still be typed into")
        #expect(vim("f(a, |b)", "di(") == "f(|)")
        #expect(vim("f(a, |b)", "dib") == "f(|)")
        #expect(vim("f(a, |b)", "da(") == "|f")
        #expect(vim("f(a, (|b))", "di(") == "f(a, (|))")
        #expect(vim("f|(a)", "di)") == "f(|)")
        #expect(vim("[a, |b]", "ci[X<esc>") == "[|X]")
        #expect(vim("a <b|c> d", "di<") == "a <|> d")
        #expect(vim("no |brackets", "di(") == "no |brackets")
        #expect(vim("{\n  a\n  |b\n}", "di{") == "{\n|}", "Lines between braces go as lines")
        #expect(vim("{\n  a\n  |b\n}", "ci{X<esc>") == "{\n  |X\n}")
    }

    @Test func paragraphsAreObjects() {
        #expect(vim("a\nb\n\n|c\nd\n\ne", "dip") == "a\nb\n\n|\ne")
        #expect(vim("|a\nb\n\nc", "dap") == "|c")
        #expect(vim("a\n|\n\nb", "dip") == "a\n|b")
        #expect(vim("a\n|b\n\nc", "yip") == "|a\nb\n\nc")
    }
}

@Suite struct VimInsertTests {

    @Test func insertModeIsEnteredAtAPlaceAndLeftWithEscape() {
        #expect(vim("ab|c", "iX<esc>") == "ab|Xc")
        #expect(vim("ab|c", "aX<esc>") == "abc|X")
        #expect(vim("  ab|c", "IX<esc>") == "  |Xabc")
        #expect(vim("|abc", "AX<esc>") == "abc|X")
        #expect(vim("  a\n|b", "kOX<esc>") == "  |X\n  a\nb", "A line opened above keeps the indent")
        #expect(vim("  |a\nb", "oX<esc>") == "  a\n  |X\nb")
        #expect(vim("|", "ihi<esc>") == "h|i")
        #expect(vim("|abc", "i<esc>") == "|abc", "Nowhere to step back to at a line's start")
        #expect(vim("ab|c", "i<c-[>") == "a|bc")
    }

    @Test func keysTypedInInsertModeAreLeftToTheTextView() {
        var session = Vim("|abc")
        session.type("i")
        #expect(session.engine.mode == .insert)
        let outcome = session.engine.press(.character("d"), text: session.text, selection: session.selection)
        #expect(!outcome.isHandled)
        #expect(outcome.edits.isEmpty)
        session.type("dw<esc>")
        #expect(session.shown == "d|wabc", "The keys were typed, not obeyed")
        #expect(session.engine.mode == .normal)
    }

    @Test func whatIsTypedInOneGoIsAskedToUndoAsOneStep() {
        var session = Vim("|foo bar")
        session.type("cw")
        #expect(session.requests == [.insertBegan])
        session.type("X<esc>")
        #expect(session.requests == [.insertBegan, .insertEnded])
    }

    @Test func theLastChangeIsMadeAgain() {
        #expect(vim("|foo bar baz", "dw.") == "|baz")
        #expect(vim("|a b c d", "dw2.") == "|d", "A count takes the place of the one the change had")
        #expect(vim("|a b c d e", "2dw.") == "|e")
        #expect(vim("|abcd", "x..") == "|d")
        #expect(vim("|foo foo", "cwbar<esc>w.") == "bar ba|r")
        #expect(vim("|a\nb", "ohello<esc>.") == "a\nhello\nhell|o\nb")
        #expect(vim("|a\nb", "A!<esc>j.") == "a!\nb|!")
        #expect(vim("|foo", "ix<esc>.") == "|xxfoo")
        #expect(vim("|a\nb\nc", "ddj.") == "|b", "A motion in between is not what is repeated")
        #expect(vim("say \"a\" \"|b\"", "ci\"X<esc>0.") == "say \"|X\" \"X\"")
        #expect(vim("|abc", "rx l.") == "xb|x")
        #expect(vim("|abc", ".") == "|abc", "Nothing to repeat yet")
        #expect(vim("|a\nb\nc", ">>j.") == "\ta\n\t|b\nc")
    }

    @Test func aRepeatedInsertTypesOnlyWhatWasTypedForward() {
        // The caret was moved back while typing, so what was typed isn't known for sure.
        var session = Vim("|ab")
        session.type("ixy")
        session.selection = NSRange(location: 0, length: 0)
        session.type("<esc>l.")
        #expect(session.shown == "|xyab", "The repeat enters and leaves insert mode and types nothing")
    }
}

@Suite struct VimVisualTests {

    @Test func visualModeSelectsFromWhereItStarted() {
        #expect(vim("|foo bar", "v") == "[f]oo bar")
        #expect(vim("|foo bar", "ve") == "[foo] bar")
        #expect(vim("foo |bar", "vb") == "[foo b]ar", "Both ends are selected")
        #expect(vim("|foo bar", "vwo") == "[foo b]ar")
        #expect(vim("|foo bar", "vwoh") == "[foo b]ar", "The other end is the one that moves now")
        #expect(vim("f|oo bar", "vwoh") == "[foo b]ar")
        #expect(vim("|foo bar", "v<esc>") == "|foo bar")
        #expect(vim("|foo bar", "vev") == "fo|o bar")
        #expect(vim("a\n|b\nc", "V") == "a\n[b\n]c")
        #expect(vim("a\n|b\nc", "Vj") == "a\n[b\nc]")
        #expect(vim("a\n|b\nc", "Vv") == "a\n[b]\nc")
        #expect(vim("fo|o b", "vV") == "[foo b]")
    }

    @Test func anOperatorActsOnWhatIsSelected() {
        #expect(vim("|foo bar", "ved") == "| bar")
        #expect(vim("|foo bar", "vex") == "| bar")
        #expect(vim("|foo bar", "vwd") == "|ar")
        #expect(vim("a\n|b\nc", "Vd") == "a\n|c")
        #expect(vim("|a\nb\nc", "Vjd") == "|c")
        #expect(vim("a|b\ncd", "vjD") == "|", "Capital D takes the lines whole")
        #expect(vim("|foo bar", "vecX<esc>") == "|X bar")
        #expect(vim("a\n  |b\nc", "VcX<esc>") == "a\n  |X\nc")
        #expect(vim("|abc", "v~") == "|Abc")
        #expect(vim("|abc", "vlU") == "|ABc")
        #expect(vim("|ABC", "vlu") == "|abC")
        #expect(vim("|a\nb\nc", "VjJ") == "a| b\nc")
        #expect(vim("|a\nb", "Vj>") == "\t|a\n\tb")
        #expect(vim("|abc", "vlrx") == "|xxc")
        #expect(vim("a|b\ncd", "vj<del>") == "|a")
        #expect(vim("a|b\ncd", "vjh<bs>") == "a|d")

        var session = Vim("|foo bar")
        session.type("vey")
        #expect(session.shown == "|foo bar")
        #expect(session.yanks == ["foo"])
        #expect(session.engine.mode == .normal)
    }

    @Test func anObjectIsSelected() {
        #expect(vim("foo b|ar baz", "viw") == "foo [bar] baz")
        #expect(vim("foo b|ar baz", "vaw") == "foo [bar ]baz")
        #expect(vim("f(a, |b)", "vi(") == "f([a, b])")
        #expect(vim("a\n|b\nc\n\nd", "vip") == "[a\nb\nc\n]\nd")
        #expect(vim("foo b|ar baz", "viwd") == "foo | baz")
    }

    @Test func pasteTakesThePlaceOfWhatIsSelected() {
        #expect(vim("|foo bar", "yiwwviwp") == "foo |foo")
        // What was replaced is what the next paste gives.
        #expect(vim("|foo bar", "yiwwviwp$p") == "foo fooba|r")
        #expect(vim("|a\nb\nc", "yyjVp") == "a\n|a\nc")
    }

    @Test func aSelectionMadeSomewhereElseIsTakenAsItIs() {
        var session = Vim("|foo bar")
        // A drag.
        #expect(session.engine.selectionDidChange(NSRange(location: 4, length: 3), in: session.text) == nil)
        #expect(session.engine.mode == .visual)
        session.selection = NSRange(location: 4, length: 3)
        session.type("d")
        #expect(session.shown == "foo| ")
        #expect(session.engine.mode == .normal)

        // A click past the end of a line puts the caret on its last character.
        var other = Vim("|foo\nbar")
        #expect(other.engine.selectionDidChange(NSRange(location: 3, length: 0), in: other.text) == NSRange(location: 2, length: 0))
        #expect(other.engine.selectionDidChange(NSRange(location: 2, length: 0), in: other.text) == nil)

        // A click while something is selected ends visual mode.
        other.type("ve")
        #expect(other.engine.mode == .visual)
        #expect(other.engine.selectionDidChange(NSRange(location: 5, length: 0), in: other.text) == nil)
        #expect(other.engine.mode == .normal)

        // In insert mode the caret goes wherever it is put.
        other.selection = NSRange(location: 5, length: 0)
        other.type("i")
        #expect(other.engine.selectionDidChange(NSRange(location: 3, length: 0), in: other.text) == nil)
    }
}

@Suite struct VimRequestTests {

    @Test func someKeysAskForWhatTheEngineCannotDo() {
        var session = Vim("|abc")
        session.type("u3u<c-r>/:zzztzb")
        #expect(session.requests == [
            .undo(1), .undo(3), .redo(1), .find, .commands, .scroll(.center), .scroll(.top), .scroll(.bottom),
        ])
        #expect(session.shown == "|abc")
    }

    @Test func escapeCallsOffACommandHalfTyped() {
        #expect(vim("|foo bar", "d<esc>w") == "foo |bar")
        #expect(vim("|foo bar", "2<esc>w") == "foo |bar")
        #expect(vim("|foo bar", "dq") == "|foo bar", "A key that isn't a motion calls it off too")
        #expect(vim("|foo bar", "dqw") == "foo |bar")
        #expect(vim("|foo bar", "gqw") == "foo |bar")
    }

    @Test func nothingHappensInAnEmptyText() {
        for keys in ["x", "dd", "dw", "p", "w", "b", "e", "j", "G", "J", "~", "diw", "dip", "yy", "%", "}", "{", ">>", "v", "Vd", "rx", "*", "n", "D", "cc<esc>"] {
            #expect(vim("|", keys) == "|", "\(keys)")
        }
    }

    /// Any keys at all leave the engine asking for edits and a selection that are in the text.
    @Test func noKeysAskForAnythingOutsideTheText() {
        let keys: [VimKey] = "hjklwbeWBE0^$_GgdcyxXDCYsSrRpPuJ~iaIAoOvV.;,fFtT{}%*#nNz<>\"'`()[]12357: ".map { VimKey.character($0) }
            + [.escape, .escape, .escape, .enter, .backspace, .delete, .tab, .left, .right, .up, .down,
               .control("d"), .control("u"), .control("f"), .control("b"), .control("r")]
        let texts = [
            "", "\n", "a", "foo bar baz\n", "one\n\ntwo (three [four] \"five\") six\n\n\n  seven {\n    eight\n  }\n",
            "e\u{301}😀 x\n\t- [ ] task\n  - nested 'quoted' <tag>",
        ]
        var generator = Seeded(state: 0x5EED)
        for text in texts {
            for _ in 0..<40 {
                var session = Vim("|" + text)
                session.selection = NSRange(location: Int.random(in: 0...session.text.length, using: &generator), length: 0)
                if let fixed = session.engine.selectionDidChange(session.selection, in: session.text) { session.selection = fixed }
                var typed: [VimKey] = []
                for _ in 0..<60 {
                    let key = keys.randomElement(using: &generator)!
                    typed.append(key)
                    session.press(key)
                    guard session.text.length < 4000 else { break }
                }
                #expect(NSMaxRange(session.selection) <= session.text.length, "\(typed)")
            }
        }
    }
}

/// Random numbers that are the same on every run, so a failure can be had again.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var value = state
        value ^= value >> 33
        value = value &* 0xff51afd7ed558ccd
        value ^= value >> 33
        return value
    }
}
