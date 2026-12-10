#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import MosaicEditor

/// Vim's keys in the Mac's editor (`VimController`): that key presses reach the engine and
/// its edits reach the text, what one undo takes back, and where the block caret is drawn.
/// What each key does to a text is `VimEngineTests`.
@MainActor
@Suite struct VimEditorTests {

    /// An editor with Vim's keys in a window nobody sees, with the keyboard.
    @MainActor
    final class Hosted {
        let view: EditorView
        let window: NSWindow
        let coordinator: Editor.Coordinator
        let pasteboard = NSPasteboard.withUniqueName()
        let findPasteboard = NSPasteboard.withUniqueName()
        var commandsShown = 0

        var textView: PaddedTextView { view.textView }
        var text: String { textView.string }
        var mode: VimMode? { textView.vim?.engine.mode }

        init(_ text: String, kind: DocumentKind = .plaintext) {
            let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
            let config = EditorConfig(kind: kind)
            view = EditorView(
                frame: frame, theme: .defaultTheme, language: nil, layerConfiguration: config.layerConfiguration,
                outlineQuery: nil, state: nil, padding: EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20),
                isSpellCheckingEnabled: false, isGrammarCheckingEnabled: false
            )
            view.appearance = NSAppearance(named: .aqua)
            // The typing rules and the editor's own undo history come with its coordinator.
            coordinator = Editor(text: .constant(text), config: config).makeCoordinator()
            view.textView.delegate = coordinator
            view.textView.string = text
            view.textView.setSelectedRange(NSRange(location: 0, length: 0))
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            window.makeFirstResponder(view.textView)
            view.vim = EditorVim { [weak self] in self?.commandsShown += 1 }
            // The person's own clipboard and search are left alone.
            view.textView.vim?.pasteboard = pasteboard
            view.textView.vim?.findPasteboard = findPasteboard
        }

        /// Closes the window and lets go of the pasteboards made for the test.
        func close() {
            window.close()
            pasteboard.releaseGlobally()
            findPasteboard.releaseGlobally()
        }

        /// Presses keys as the keyboard would: each character is a key, and "<esc>", "<cr>"
        /// and "<c-r>" (Control with a letter) are the keys with names.
        func type(_ keys: String) {
            var rest = Substring(keys)
            while let first = rest.first {
                var characters = String(first)
                var code: UInt16 = 0
                var flags: NSEvent.ModifierFlags = []
                var taken = 1
                if first == "<", let close = rest.firstIndex(of: ">") {
                    let name = rest[rest.index(after: rest.startIndex)..<close]
                    taken = name.count + 2
                    switch name {
                    case "esc": (characters, code) = ("\u{1B}", 53)
                    case "cr": (characters, code) = ("\r", 36)
                    default:
                        if name.count == 3, name.hasPrefix("c-"), let letter = name.last {
                            characters = String(letter)
                            flags = .control
                        } else {
                            taken = 1
                        }
                    }
                }
                rest = rest.dropFirst(taken)
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                )!
                textView.keyDown(with: event)
            }
        }

        /// Lets the events that have been pressed be over, as far as undo's grouping goes.
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }

        /// The text with "|" at the caret, or "[" and "]" around what is selected.
        var shown: String {
            let shown = NSMutableString(string: text)
            let selection = textView.selectedRange()
            if selection.length > 0 {
                shown.insert("]", at: NSMaxRange(selection))
                shown.insert("[", at: selection.location)
            } else {
                shown.insert("|", at: selection.location)
            }
            return shown as String
        }

        /// The block that marks the caret in normal mode, when it is showing.
        var block: NSView? {
            textView.subviews.first { String(describing: Swift.type(of: $0)) == "VimCaretView" && !$0.isHidden }
        }
    }

    @Test func keysAreCommandsAndTypeNothing() {
        let hosted = Hosted("foo bar baz")
        defer { hosted.close() }
        #expect(hosted.mode == .normal)
        hosted.type("w")
        #expect(hosted.shown == "foo |bar baz")
        hosted.type("dw")
        #expect(hosted.shown == "foo |baz")
        // Keys that are no command are not typed either.
        hosted.type("q&")
        #expect(hosted.shown == "foo |baz")
    }

    @Test func insertModeTypesAsTheEditorAlwaysDid() {
        let hosted = Hosted("- one", kind: .markdown)
        defer { hosted.close() }
        hosted.type("A")
        #expect(hosted.mode == .insert)
        hosted.type(" two<cr>three")
        #expect(hosted.text == "- one two\n- three", "Return goes on with the list, by the typing rules")
        hosted.type("<esc>")
        #expect(hosted.mode == .normal)
        #expect(hosted.shown == "- one two\n- thre|e")
    }

    @Test func aCommandsEditsAreNotTyping() {
        let hosted = Hosted("- one", kind: .markdown)
        defer { hosted.close() }
        hosted.type("oX<esc>")
        #expect(hosted.text == "- one\nX", "A line opened by `o` is empty: the rules don't see it as Return")
    }

    @Test func oneUndoTakesBackACommandWithWhatWasTypedAfterIt() {
        let hosted = Hosted("foo bar baz")
        defer { hosted.close() }
        hosted.type("w")
        hosted.settle()
        hosted.type("cw")
        hosted.settle()
        hosted.type("h")
        hosted.settle()
        hosted.type("i")
        hosted.settle()
        hosted.type("<esc>")
        hosted.settle()
        #expect(hosted.shown == "foo h|i baz")

        hosted.type("u")
        hosted.settle()
        #expect(hosted.shown == "foo |bar baz", "The word and what was typed in its place came back in one step")
        hosted.type("<c-r>")
        hosted.settle()
        #expect(hosted.text == "foo hi baz")
        #expect(hosted.mode == .normal)

        // Each command is a step of its own.
        hosted.type("0")
        hosted.type("x")
        hosted.settle()
        hosted.type("x")
        hosted.settle()
        #expect(hosted.text == "o hi baz")
        hosted.type("u")
        hosted.settle()
        #expect(hosted.shown == "|oo hi baz")
        hosted.type("2u")
        hosted.settle()
        #expect(hosted.text == "foo bar baz")
    }

    @Test func undoFromTheMenuWhileTypingLeavesUndoWorking() {
        let hosted = Hosted("foo")
        defer { hosted.close() }
        hosted.type("A")
        hosted.settle()
        hosted.type("!")
        hosted.settle()
        #expect(hosted.text == "foo!")
        hosted.coordinator.undoManager.undo()
        hosted.settle()
        #expect(hosted.text == "foo")
        hosted.type("?")
        hosted.settle()
        hosted.type("<esc>")
        hosted.settle()
        #expect(hosted.text == "foo?")
        hosted.type("u")
        hosted.settle()
        #expect(hosted.text == "foo")
        #expect(hosted.coordinator.undoManager.groupingLevel == 0)
    }

    @Test func yanksGoToThePasteboardAndPasteComesFromIt() {
        let hosted = Hosted("foo bar")
        defer { hosted.close() }
        hosted.type("yiw")
        #expect(hosted.pasteboard.string(forType: .string) == "foo")
        // Something copied elsewhere since.
        hosted.pasteboard.clearContents()
        hosted.pasteboard.setString("X", forType: .string)
        hosted.type("P")
        #expect(hosted.text == "Xfoo bar")
        // A delete stays off the pasteboard.
        hosted.type("x")
        #expect(hosted.pasteboard.string(forType: .string) == "X")

        hosted.type("w*")
        #expect(hosted.findPasteboard.string(forType: .string) == "bar")
    }

    @Test func aColonShowsTheAppsCommands() {
        let hosted = Hosted("foo")
        defer { hosted.close() }
        hosted.type(":")
        #expect(hosted.commandsShown == 1)
        #expect(hosted.text == "foo")
    }

    @Test func theCaretIsABlockOnTheCharacterInNormalMode() throws {
        let hosted = Hosted("foo bar\n\nbaz")
        defer { hosted.close() }
        let first = try #require(hosted.block).frame
        #expect(first.width > 4, "As wide as the letter it is on")
        #expect(abs(first.minX - 20) < 1 && abs(first.minY - 20) < 1, "On the first character, inside the padding")
        #expect(hosted.textView.insertionPointColor == .clear)

        hosted.type("w")
        let second = try #require(hosted.block).frame
        #expect(second.minX > first.maxX)
        #expect(abs(second.minY - first.minY) < 0.5)

        // An empty line has no character, and the block is still there.
        hosted.type("j")
        #expect(hosted.shown == "foo bar\n|\nbaz")
        let empty = try #require(hosted.block).frame
        #expect(empty.width > 4)
        #expect(empty.minY > first.maxY - 1)
        #expect(abs(empty.minX - 20) < 1)

        // Typing has the caret the Mac draws.
        hosted.type("i")
        #expect(hosted.block == nil)
        #expect(hosted.textView.insertionPointColor != .clear)
        hosted.type("<esc>v")
        #expect(hosted.block == nil, "What is selected shows where visual mode is")
    }

    @Test func aClickPastALinesEndPutsTheCaretOnItsLastCharacter() {
        let hosted = Hosted("foo\nbar")
        defer { hosted.close() }
        hosted.textView.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(hosted.shown == "fo|o\nbar")
        // A selection dragged out is visual mode.
        hosted.textView.setSelectedRange(NSRange(location: 4, length: 3))
        #expect(hosted.mode == .visual)
        hosted.type("d")
        #expect(hosted.shown == "foo\n|")
        #expect(hosted.mode == .normal)
    }

    @Test func withoutVimTheKeysTypeAgain() {
        let hosted = Hosted("foo")
        defer { hosted.close() }
        hosted.type("x")
        #expect(hosted.text == "oo")
        hosted.view.vim = nil
        #expect(hosted.block == nil)
        #expect(hosted.textView.insertionPointColor != .clear)
        hosted.type("x")
        #expect(hosted.text == "xoo")
    }

    @Test func textThatCannotBeChangedIsLeftToTheMac() {
        let hosted = Hosted("foo bar")
        defer { hosted.close() }
        hosted.textView.isEditable = false
        hosted.type("dw")
        #expect(hosted.text == "foo bar")
    }
}
#endif
