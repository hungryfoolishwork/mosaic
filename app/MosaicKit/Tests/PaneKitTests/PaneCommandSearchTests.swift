import Foundation
import SwiftUI
import Testing

@testable import PaneKit

/// The query the palette ranks with, as an app ranks its own choices with it: what a text scores, the same
/// text kept folded, and which of two matches is the better.
@Suite struct PaneCommandQueryTests {

    @Test func aTextScoresByWhereTheQuerysLettersAreInIt() {
        let notes = PaneCommandQuery("notes")
        // Five letters, the first at the start of a word, each of the rest right after the one before, at
        // the start of the text, less a point for every eight characters of it.
        #expect(notes.score(in: "notes.md") == 5 + 8 + 16 + 16 - 1)
        // The same letters further in: no start of the text, and more of it.
        #expect(notes.score(in: "archive/notes/2019.md") == 5 + 8 + 16 - 2)
        // In the middle of a word.
        #expect(notes.score(in: "footnotes") == 5 + 16 - 1)
        #expect(notes.score(in: "nothing") == nil)

        // Case and the query's white space don't count.
        #expect(PaneCommandQuery("NOTES").score(in: "Notes.md") == 44)
        #expect(PaneCommandQuery("no tes").score(in: "notes.md") == 44)
        // Letters apart from one another, each at the start of a word.
        #expect(PaneCommandQuery("spd").score(in: "Split Pane Down") == (1 + 8) + (1 + 4) + (1 + 8) - 1)
        #expect(PaneCommandQuery("down split").score(in: "Split Pane Down") == nil)
    }

    @Test func anEmptyQueryMatchesEverythingAndRanksNothing() {
        for text in ["", " ", "\t\n"] {
            let query = PaneCommandQuery(text)
            #expect(query.isEmpty)
            #expect(query.score(in: "anything") == 0)
            #expect(query.score(in: "") == 0)
        }
        #expect(!PaneCommandQuery("a").isEmpty)
        #expect(PaneCommandQuery("a").score(in: "") == nil)
    }

    @Test func lettersOutsideASCIIAreLettersToo() {
        // A letter after an accented letter is in the middle of a word, and one after a dash starts one.
        #expect(PaneCommandQuery("s").score(in: "és") == 1)
        #expect(PaneCommandQuery("s").score(in: "é s") == 1 + 8)
        #expect(PaneCommandQuery("s").score(in: "é—s") == 1 + 8)
        #expect(PaneCommandQuery("s").score(in: "②s") == 1)

        // An accent typed as one character finds the same letter written as two, and the other way about.
        let composed = "R\u{E9}sum\u{E9}.md"
        let decomposed = "Re\u{301}sume\u{301}.md"
        for query in ["r\u{E9}sum\u{E9}", "re\u{301}sume\u{301}", "R\u{C9}SUM\u{C9}"] {
            #expect(PaneCommandQuery(query).score(in: composed) == 6 + 8 + 20 + 16 - 1, "\(query)")
            #expect(PaneCommandQuery(query).score(in: decomposed) == 6 + 8 + 20 + 16 - 1, "\(query)")
        }
        // A query in another script is matched a character at a time, never a byte of one.
        #expect(PaneCommandQuery("ノート").score(in: "日本語/ノート.md") == 3 + 8 + 8 - 1)
        #expect(PaneCommandQuery("é").score(in: "à©") == nil)
        #expect(PaneCommandQuery("ö").score(in: "über") == nil)
    }

    @Test func aTextKeptFoldedScoresAsTheTextItselfDoes() {
        let texts = [
            "notes.md", "archive/notes/2019.md", "Split Pane Down", "README", "", "R\u{E9}sum\u{E9}.md", "Re\u{301}sume\u{301}.md",
            "日本語/ノート.md", "über—uns.txt", "a b\u{A0}c.txt", "x²y.txt", "Books/World Brain/Chapter 11.md",
        ]
        for typed in ["n", "notes", "sp d", "re", "résumé", "ノート", "uns", "c", "2", ".md", "/", "world chap", "zz"] {
            let query = PaneCommandQuery(typed)
            for text in texts {
                var folded = PaneCommandQuery.folded(text)
                let isASCII = folded.utf8.allSatisfy { $0 < 0x80 }
                let characters = folded.unicodeScalars.count
                let scores = folded.withUTF8 { bytes in
                    (query.score(inFolded: bytes), query.score(inFolded: bytes, characters: characters))
                }
                #expect(scores.0 == query.score(in: text), "\(typed) in \(text)")
                #expect(scores.1 == query.score(in: text), "\(typed) in \(text), with its characters counted")
                if isASCII { #expect(characters == folded.utf8.count) }
            }
        }
        #expect(PaneCommandQuery.folded("ÉCOLE/Notes.MD") == "école/notes.md")
        #expect(Array(PaneCommandQuery.folded("E\u{301}").utf8) == [0xC3, 0xA9])
    }

    @Test func theBetterOfTwoMatchesHasTheHigherScoreAndThenTheTitle() throws {
        let query = PaneCommandQuery("notes")
        // The same score, once from the title and once from a keyword.
        let byTitle = try #require(query.match(title: "notes.md", keywords: ["archive/notes.md"]))
        let byKeyword = try #require(query.match(title: "a.md", keywords: ["x", "notes/a.md"]))
        #expect(byTitle.score == 44 && byTitle.isInTitle)
        #expect(byKeyword.score == 44 && !byKeyword.isInTitle)
        #expect(byTitle > byKeyword)

        // A higher score is better wherever it came from.
        let lesser = try #require(query.match(title: "footnotes"))
        #expect(lesser.isInTitle && byKeyword > lesser)
        #expect(query.match(title: "nothing", keywords: ["nor this"]) == nil)

        // The scores an app worked out itself make the same match.
        #expect(PaneCommandQuery.Match(title: 44, keywords: 27) == byTitle)
        #expect(PaneCommandQuery.Match(title: nil, keywords: 44) == byKeyword)
        #expect(PaneCommandQuery.Match(title: 44, keywords: 44)?.isInTitle == true)
        #expect(PaneCommandQuery.Match(title: nil, keywords: nil) == nil)
    }
}

/// A prompt whose choices are found for what is typed, and what the palette does with them.
@MainActor
@Suite struct PaneCommandSearchTests {

    /// A command whose prompt finds its choices, and what it was asked to find.
    @MainActor
    final class Library {
        var asked: [String] = []
        var found: [PaneCommandSection] = []

        func command(sections: [PaneCommandSection] = []) -> PaneCommand {
            PaneCommand(id: "find", title: "Find Book") {
                PaneCommandPrompt(placeholder: "Title", sections: sections, search: { typed in
                    self.asked.append(typed)
                    return self.found
                })
            }
        }
    }

    func choice(_ title: String, enabled: Bool = true) -> PaneCommand {
        PaneCommand(id: title, title: title, isEnabled: enabled) {}
    }

    @Test func aPromptThatSearchesListsWhatItFindsAsItFindsIt() throws {
        let library = Library()
        // Not what narrowing by the text would give, nor in the order ranking would put them.
        library.found = [PaneCommandSection("Shelf", commands: [choice("Zebra"), choice("Apple")])]
        let prompt = try #require(library.command(sections: [PaneCommandSection(commands: [choice("Unlisted")])]).prompt?())

        let results = prompt.results(matching: " App le")
        #expect(library.asked == [" App le"], "The text goes to the search as it was typed")
        #expect(results.map(\.title) == ["Shelf"])
        #expect(results.flatMap(\.commands).map(\.id) == ["Zebra", "Apple"])

        // Before anything is typed it is asked too, and may list nothing.
        library.found = []
        #expect(prompt.results(matching: "").isEmpty)
        #expect(library.asked == [" App le", ""])

        // A prompt without a search narrows its sections, as it did.
        let plain = PaneCommandPrompt(sections: [PaneCommandSection(commands: [choice("Zebra"), choice("Apple")])])
        #expect(plain.results(matching: "app").flatMap(\.commands).map(\.id) == ["Apple"])
    }

    @Test func aCommandWhosePromptSearchesIsNeverASubmenu() throws {
        let library = Library()
        library.found = [PaneCommandSection(commands: [choice("Zebra")])]
        // With nothing else to list, and with sections that would make a submenu of any other prompt.
        #expect(library.command().submenu == nil)
        let sections = [PaneCommandSection(commands: [choice("Zebra"), choice("Apple")])]
        #expect(library.command(sections: sections).submenu == nil)
        #expect(PaneCommand(id: "pick", title: "Pick") { PaneCommandPrompt(sections: sections) }.submenu != nil)
        #expect(library.asked.isEmpty, "A menu doesn't search to find that out")

        // Run from anywhere, it shows the palette on its prompt.
        let store = PaneStore<String>()
        store.open("a")
        store.run(library.command())
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == "find")
    }

    @Test func ofTwoCommandsThatMatchEquallyTheOneMatchedByItsTitleIsFirst() {
        let sections = [PaneCommandSection(commands: [
            PaneCommand(id: "keyword", title: "a.md", keywords: ["notes/a.md"]) {},
            PaneCommand(id: "lesser", title: "footnotes") {},
            PaneCommand(id: "title", title: "notes.md", keywords: ["archive/notes.md"]) {},
            PaneCommand(id: "second", title: "b.md", keywords: ["notes/b.md"]) {},
        ])]
        let results = PaneCommandFilter.results(in: sections, matching: "notes")
        // The title comes first though it is listed later. The keywords keep the order they were listed in.
        #expect(results.flatMap(\.commands).map(\.id) == ["title", "keyword", "second", "lesser"])
    }

    @Test func returnRunsTheBestMatchForWhatIsTypedUnlessAnotherRowWasChosen() {
        let results = [
            PaneCommandSection(commands: [choice("Off", enabled: false), choice("First")]),
            PaneCommandSection("More", commands: [choice("Second")]),
        ]
        // Typing selects the first row that can run.
        #expect(PaneCommandPalette.selection(nil, in: results, isTyping: true) == "First")
        // A row the arrow keys or the pointer chose stays chosen while it is listed.
        #expect(PaneCommandPalette.selection("Second", in: results, isTyping: true) == "Second")
        #expect(PaneCommandPalette.selection("Second", in: results, isTyping: false) == "Second")
        // With nothing typed, nothing is selected until a row is chosen.
        #expect(PaneCommandPalette.selection(nil, in: results, isTyping: false) == nil)

        // Results that came in after the typing, as a search's can, are chosen from in the same way: a row
        // that has gone, or can no longer run, gives way to the best match.
        #expect(PaneCommandPalette.selection("Gone", in: results, isTyping: true) == "First")
        #expect(PaneCommandPalette.selection("Off", in: results, isTyping: true) == "First")
        #expect(PaneCommandPalette.selection("Gone", in: results, isTyping: false) == nil)
        #expect(PaneCommandPalette.selection("First", in: [], isTyping: true) == nil)
    }

    @Test func theArrowKeysMoveAmongTheRowsThatCanRunAndStopAtTheEnds() {
        let results = [
            PaneCommandSection(commands: [choice("First"), choice("Off", enabled: false)]),
            PaneCommandSection("More", commands: [choice("Second"), choice("Third")]),
        ]
        let move = { (offset: Int, selected: String?) in
            PaneCommandPalette.selection(movedBy: offset, from: selected, in: results)
        }
        // Down from the best match, which typing selected, is the next row that can run.
        #expect(move(1, "First") == "Second")
        #expect(move(1, "Second") == "Third")
        #expect(move(1, "Third") == "Third")
        #expect(move(-1, "Second") == "First")
        #expect(move(-1, "First") == "First")
        // With no row selected, down takes the first and up the last.
        #expect(move(1, nil) == "First")
        #expect(move(-1, nil) == "Third")
        #expect(PaneCommandPalette.selection(movedBy: 1, from: nil, in: []) == nil)
    }

    /// A choice that stands for text, which Tab can complete to.
    func choice(_ title: String, completion: String, enabled: Bool = true) -> PaneCommand {
        var command = choice(title, enabled: enabled)
        command.completion = completion
        return command
    }

    @Test func tabCompletesWhatIsTypedToTheSelectedRow() {
        let results = [
            PaneCommandSection(commands: [choice("Off", completion: "off/", enabled: false), choice("Books", completion: "Books/")]),
            PaneCommandSection("More", commands: [choice("notes.md", completion: "Books/notes.md"), choice("Plain")]),
        ]
        let complete = { (selected: String?, text: String) in
            PaneCommandPalette.completion(of: selected, in: results, replacing: text)
        }
        // The row the arrow keys or the pointer chose, in any section.
        #expect(complete("Books", "bo") == "Books/")
        #expect(complete("notes.md", "bo") == "Books/notes.md")
        // With no row chosen it is the best match, which typing selected and return would run.
        let best = PaneCommandPalette.selection(nil, in: results, isTyping: true)
        #expect(best == "Books" && complete(best, "bo") == "Books/")

        // Nothing to complete to: no row selected, as before anything is typed, a row that stands for no
        // text, one that can't run or isn't listed, and a field that already holds the row's text.
        #expect(complete(PaneCommandPalette.selection(nil, in: results, isTyping: false), "") == nil)
        #expect(complete("Plain", "pl") == nil)
        #expect(complete("Off", "of") == nil)
        #expect(complete("Gone", "go") == nil)
        #expect(complete("Books", "Books/") == nil)
        #expect(PaneCommandPalette.completion(of: "Books", in: [], replacing: "bo") == nil)
    }

    @Test func tabIsThePalettesOnlyInAPromptThatCompletes() throws {
        // A command and a prompt complete nothing unless they say so.
        #expect(choice("Plain").completion == nil)
        #expect(!PaneCommandPrompt().completes)

        // The palette with no prompt showing, and every kind of prompt there was before: one that takes
        // text, one that offers choices, and one that searches. Tab is the field's own in each.
        let library = Library()
        library.found = [PaneCommandSection(commands: [choice("Books", completion: "Books/")])]
        #expect(!PaneCommandPalette.keepsTab(for: nil))
        #expect(!PaneCommandPalette.keepsTab(for: PaneCommandPrompt(placeholder: "Name") { _ in }))
        #expect(!PaneCommandPalette.keepsTab(for: PaneCommandPrompt(sections: library.found)))
        // Not even with rows that stand for text: it is the prompt that says Tab completes.
        #expect(!PaneCommandPalette.keepsTab(for: try #require(library.command().prompt?())))
        #expect(library.asked.isEmpty, "Nothing is searched to find that out")

        // A prompt that completes keeps the key whatever it lists, so with nothing to complete to the
        // keyboard still stays in the field.
        let completing = PaneCommandPrompt(placeholder: "Path", search: { _ in [] }, completes: true)
        #expect(PaneCommandPalette.keepsTab(for: completing))
        #expect(PaneCommandPalette.completion(of: nil, in: completing.results(matching: "nope/"), replacing: "nope/") == nil)

        // Completing changes nothing else about a prompt: it searches, and is never a submenu.
        let command = PaneCommand(id: "go", title: "Go") { completing }
        #expect(command.submenu == nil)
    }

    #if os(macOS)
    /// The palette listing one command, drawn into a bitmap.
    private func draw(_ command: PaneCommand) async throws -> NSBitmapImageRep {
        _ = NSApplication.shared
        let palette = PaneCommandPalette(
            sections: [PaneCommandSection(commands: [command])], placeholder: "Search", placement: .floating,
            isActive: false, promptID: .constant(nil), refusal: .constant(nil), onSubmit: { _, _ in false }, onDismiss: {}
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 120), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: palette.frame(width: 360, height: 120, alignment: .top))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// Whether two bitmaps of one size differ anywhere in a span of columns, given as fractions of the width.
    private func differ(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, from start: Double, to end: Double) -> Bool {
        let columns = Int(Double(a.pixelsWide) * start)..<Int(Double(a.pixelsWide) * end)
        for y in 0..<a.pixelsHigh {
            for x in columns where a.colorAt(x: x, y: y) != b.colorAt(x: x, y: y) { return true }
        }
        return false
    }

    @Test func aCommandsDetailIsDrawnBesideItsTitleAndGivesWayToIt() async throws {
        let plain = PaneCommand(id: "a", title: "README.md") {}
        var detailed = plain
        detailed.detail = "Sources/MosaicEditor"
        #expect(plain.detail == nil)

        let without = try await draw(plain)
        let with = try await draw(detailed)
        #expect(without.pixelsWide == with.pixelsWide && without.pixelsHigh == with.pixelsHigh)
        // The title is where it was, and there is something after it.
        #expect(!differ(without, with, from: 0, to: 0.25))
        #expect(differ(without, with, from: 0.3, to: 0.9))

        // A title that needs the whole row gets it: the row is as it would be with no detail at all, with
        // no stub of one left at the end.
        var long = PaneCommand(id: "a", title: "A very long file name that goes on and on and on.md") {}
        let alone = try await draw(long)
        long.detail = "Sources/MosaicEditor"
        #expect(!differ(alone, try await draw(long), from: 0, to: 1))
    }
    #endif
}
