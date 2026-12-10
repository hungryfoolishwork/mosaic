#if os(macOS)
import AppKit
import MosaicCore
import MosaicProtocol
import PaneKit
import SwiftUI
import Testing

@testable import MosaicKit

/// The Text viewer in a window: a file in a pane's editor, typed into and saved, with the window's own
/// shortcuts beside it.
///
/// The window is never the key window, so this shows where a key goes once it has arrived in the window,
/// not that the system sends keys to the window.
@MainActor
@Suite(.serialized) struct TextViewerTests {

    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let `return`: UInt16 = 36
    static let tab: UInt16 = 48
    static let escape: UInt16 = 53

    /// A window that does with a key down what a key window does, short of running a shortcut. A key held
    /// with ⌘ that gets as far as the window is one its shortcuts are offered, and is kept in `offered`: what
    /// SwiftUI then runs for a key made up by a test is not dependable. Any other key the window hands on
    /// itself, to whatever has the keyboard focus, and to nothing when nothing has: left to itself the window
    /// would play the alert sound for the key.
    ///
    /// The handing on is `NSWindow`'s own, and has to be. SwiftUI takes the keys an `onKeyPress` answers
    /// from inside it, so an arrow key or Tab given straight to the first responder's `keyDown(with:)` never
    /// gets to the palette's field as one, though letters and Return do.
    final class TypingWindow: NSWindow {
        /// The keys held with ⌘ that reached the window, which a key the editor claims never does.
        var offered: [NSEvent] = []

        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

        override func sendEvent(_ event: NSEvent) {
            guard event.type == .keyDown else { return super.sendEvent(event) }
            // A key pressed in another test's window, which ran at the same time, is not for this one.
            guard event.window === self else { return }
            if event.modifierFlags.contains(.command) {
                offered.append(event)
            } else if let responder = firstResponder, responder !== self {
                super.sendEvent(event)
            }
        }

        /// With no key window, the app offers a shortcut to every window in turn before it sends the key
        /// anywhere. None is run here.
        override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

        /// Where a key that nothing with the keyboard focus took ends up. The window would play the alert
        /// sound for it.
        override func keyDown(with event: NSEvent) {}
    }

    /// A view that takes the keyboard focus and does nothing with a key, standing in for a control the
    /// person has moved the keyboard to.
    final class KeyView: NSView {
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {}
    }

    @MainActor
    struct Hosted {
        let state: AppState
        let window: TypingWindow
        let scratch: Scratch

        var panes: PaneStore<Route> { state.panes }

        func onDisk(_ name: String) -> String? {
            try? String(contentsOf: scratch.url.appending(path: name), encoding: .utf8)
        }

        /// The text view of the editor showing text that starts with `prefix`.
        func editor(showing prefix: String) -> NSTextView? {
            func find(in view: NSView) -> NSTextView? {
                if let text = view as? NSTextView, text.string.hasPrefix(prefix) { return text }
                return view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }

        /// Every editor in the window that isn't a field's.
        var editors: [NSTextView] {
            func find(in view: NSView) -> [NSTextView] {
                if let text = view as? NSTextView, !text.isFieldEditor { return [text] }
                return view.subviews.flatMap(find)
            }
            return window.contentView.map(find) ?? []
        }

        /// Whether text laid out for reading in the window, as the Markdown viewer lays it out, says
        /// `words` somewhere. Each run of text that can be selected has a view of its own there, which gives
        /// its words as its accessibility value. An editor's text doesn't count: it is looked for with
        /// `editor(showing:)`.
        func reads(_ words: String) -> Bool {
            func says(_ view: NSView) -> Bool {
                guard !(view is NSTextView) else { return false }
                if (view.accessibilityValue() as? String)?.contains(words) == true { return true }
                return view.subviews.contains(where: says)
            }
            return window.contentView.map(says) ?? false
        }

        /// Waits for an editor to show text that starts with `prefix`.
        func waitForEditor(showing prefix: String) async throws -> NSTextView {
            for _ in 0..<100 where editor(showing: prefix) == nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            return try #require(editor(showing: prefix))
        }

        /// Waits for a file on disk to read as `text`.
        func waitForDisk(_ name: String, toBe text: String) async throws {
            for _ in 0..<100 where onDisk(name) != text {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(onDisk(name) == text)
        }

        /// Puts the caret in an editor's text, as a click there does.
        func click(into text: NSTextView, at location: Int) {
            window.makeFirstResponder(text)
            text.setSelectedRange(NSRange(location: location, length: 0))
        }

        /// Whether the caret is in an editor's text.
        func hasCaret(_ text: NSTextView) -> Bool {
            window.firstResponder === text
        }

        /// Waits for the caret to be in an editor's text, or to be out of it.
        func waitForCaret(in text: NSTextView, toBe expected: Bool = true) async throws {
            for _ in 0..<100 where hasCaret(text) != expected {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(hasCaret(text) == expected)
            try await settle()
        }

        /// The text field being edited in the window, such as the palette's or a tab's name.
        var editedField: NSTextField? {
            func find(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.currentEditor() != nil { return field }
                return view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }

        /// Waits until a text field in the window is being edited.
        func waitForEditedField() async throws -> NSTextField {
            for _ in 0..<100 where editedField == nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            let field = try #require(editedField)
            try await settle()
            return field
        }

        /// Puts a view in the window's title bar and returns what holds it there, to be taken out with
        /// `removeFromParent()`. The view is then in the window but outside what SwiftUI lays out: a hosting
        /// view is not to be given subviews of its own.
        func addToTitleBar(_ view: NSView) -> NSTitlebarAccessoryViewController {
            let accessory = NSTitlebarAccessoryViewController()
            accessory.view = view
            accessory.layoutAttribute = .trailing
            window.addTitlebarAccessoryViewController(accessory)
            return accessory
        }

        /// Lets SwiftUI and the window's keyboard focus catch up with a change.
        func settle() async throws {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }

        /// Sends a key down the way the app does. The editor picks up the keys it claims there, the folder
        /// list its own, and the rest go to the window's shortcuts or to whatever has its keyboard focus.
        func press(
            _ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false
        ) async throws {
            // What the system sends for each key. Arrow keys always carry these two flags.
            let arrows = [
                TextViewerTests.left: "\u{F702}", TextViewerTests.right: "\u{F703}",
                TextViewerTests.down: "\u{F701}", TextViewerTests.up: "\u{F700}",
            ]
            let keys = [TextViewerTests.tab: "\t", TextViewerTests.escape: "\u{1B}"]
            let characters = arrows[keyCode] ?? keys[keyCode] ?? "\r"
            try send(
                characters, keyCode: keyCode, modifiers: modifiers.union(arrows[keyCode] == nil ? [] : [.numericPad, .function]),
                isRepeat: isRepeat
            )
            try await Task.sleep(for: .milliseconds(50))
        }

        /// Presses a shortcut, and says whether it got as far as the window, for the window's shortcuts to
        /// answer. False when something took the key first, as the editor does with the keys it claims.
        func isOffered(_ shortcut: KeyboardShortcut) async throws -> Bool {
            let arrows: [Character: (code: UInt16, characters: String)] = [
                KeyEquivalent.upArrow.character: (126, "\u{F700}"), KeyEquivalent.downArrow.character: (125, "\u{F701}"),
                KeyEquivalent.leftArrow.character: (123, "\u{F702}"), KeyEquivalent.rightArrow.character: (124, "\u{F703}"),
            ]
            let codes: [Character: UInt16] = [
                "d": 2, "o": 31, "p": 35, "r": 15, "t": 17, "w": 13, "[": 33, "]": 30, "/": 44, "=": 24, KeyEquivalent.return.character: 36,
            ]
            var modifiers: NSEvent.ModifierFlags = []
            if shortcut.modifiers.contains(.command) { modifiers.insert(.command) }
            if shortcut.modifiers.contains(.shift) { modifiers.insert(.shift) }
            if shortcut.modifiers.contains(.option) { modifiers.insert(.option) }
            if shortcut.modifiers.contains(.control) { modifiers.insert(.control) }

            let count = window.offered.count
            if let arrow = arrows[shortcut.key.character] {
                try send(arrow.characters, keyCode: arrow.code, modifiers: modifiers.union([.numericPad, .function]), isRepeat: false)
            } else {
                // A key this doesn't know has been given a shortcut since. It needs its code here.
                let code = try #require(codes[shortcut.key.character])
                try send(String(shortcut.key.character), keyCode: code, modifiers: modifiers, isRepeat: false)
            }
            try await Task.sleep(for: .milliseconds(20))
            return window.offered.count > count
        }

        /// Presses the key for each character in turn, or goes on holding it down when `isRepeat`.
        ///
        /// - Parameter pressedAt: When the keys were pressed, for ones that arrive late. Nil is now.
        func type(_ characters: String, isRepeat: Bool = false, pressedAt: TimeInterval? = nil) async throws {
            for character in characters {
                // The text goes by the characters, so every letter can come from one key.
                try send(String(character), keyCode: 0, modifiers: [], isRepeat: isRepeat, pressedAt: pressedAt)
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        private func send(
            _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isRepeat: Bool,
            pressedAt: TimeInterval? = nil
        ) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: pressedAt ?? ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: keyCode
            ))
            // The app hands a key to the window that was last asked to be key, and plays the alert sound
            // for a key sent to any other. Another suite's window may have asked since this one did.
            window.makeKey()
            NSApp.sendEvent(event)
        }
    }

    /// A window on a workspace with two text files, a Markdown file and a folder with a text file in it. One
    /// pane shows `route`, which is the first text file unless another is asked for.
    ///
    /// - Parameters:
    ///   - saveDelay: How long typing has to pause before a save. Much shorter than the app's, which every
    ///     test that waits for a save would otherwise wait out.
    ///   - prepare: Changes the files before the workspace is opened.
    func host(
        showing route: Route = .file("notes.txt"), saveDelay: Duration = .milliseconds(50),
        prepare: (Scratch) throws -> Void = { _ in }
    ) async throws -> Hosted {
        _ = NSApplication.shared
        let scratch = try Scratch()
        try scratch.write("one\ntwo\n", to: "notes.txt")
        try scratch.write("other\n", to: "other.txt")
        try scratch.write("# Title\n", to: "README.md")
        try scratch.write("held\n", to: "Drafts/held.txt")
        try prepare(scratch)

        let state = AppState(defaults: nil)
        state.saveDelay = saveDelay
        await state.openWorkspace(at: scratch.url)
        state.panes.open(route)
        return show(state, scratch: scratch)
    }

    /// A window on what `state` has open.
    func show(_ state: AppState, scratch: Scratch) -> Hosted {
        _ = NSApplication.shared
        // The window of the test before is put away, with everything in it that listens for keys.
        Self.window?.contentView = nil
        Self.window?.close()

        let window = TypingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AppRoot().environment(state))
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.orderFront(nil)
        window.makeKey()
        Self.window = window
        return Hosted(state: state, window: window, scratch: scratch)
    }

    /// The window of the test that is running, or of the one that ran last.
    private static var window: NSWindow?

    @Test func whatIsTypedIsSavedToTheFile() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        #expect(text.isEditable)

        hosted.click(into: text, at: 0)
        text.insertText("zero\n", replacementRange: text.selectedRange())
        #expect(hosted.onDisk("notes.txt") == "one\ntwo\n")
        try await hosted.waitForDisk("notes.txt", toBe: "zero\none\ntwo\n")
    }

    @Test func aChangeOnDiskShowsInTheEditor() async throws {
        let hosted = try await host()
        _ = try await hosted.waitForEditor(showing: "one")
        try hosted.scratch.write("changed elsewhere\n", to: "notes.txt")
        _ = try await hosted.waitForEditor(showing: "changed elsewhere")
    }

    @Test func leavingTheFileSavesWhatWasTyped() async throws {
        // A pause too long to end here, so the save is the one made on leaving.
        let hosted = try await host(saveDelay: .seconds(60))
        let text = try await hosted.waitForEditor(showing: "one")
        hosted.click(into: text, at: 0)
        text.insertText("zero\n", replacementRange: text.selectedRange())

        // Before the save that follows a pause in typing.
        hosted.panes.open(.folder(WorkspacePath.root))
        try await hosted.waitForDisk("notes.txt", toBe: "zero\none\ntwo\n")
    }

    @Test func markdownIsEditedWhenItIsShownAsText() async throws {
        let hosted = try await host()
        hosted.panes.open(.file("README.md", viewer: "text"))
        let text = try await hosted.waitForEditor(showing: "# Title")

        hosted.click(into: text, at: (text.string as NSString).length)
        text.insertText("- one", replacementRange: text.selectedRange())
        // Return goes on with the list.
        text.insertText("\n", replacementRange: text.selectedRange())
        text.insertText("two", replacementRange: text.selectedRange())
        try await hosted.waitForDisk("README.md", toBe: "# Title\n- one\n- two")
    }

    @Test func aFileIsReadInOnePaneWhileItIsWrittenInThePaneBesideIt() async throws {
        let hosted = try await host(showing: .file("README.md"))
        // Laid out for reading, with no editor in the window.
        #expect(await eventually { hosted.reads("Title") })
        #expect(hosted.editor(showing: "# Title") == nil)
        let reading = try #require(hosted.panes.focusedPane?.id)

        // The same file beside it, shown as text there by that pane's choice.
        hosted.panes.open(.file("README.md"), in: .split(.right))
        #expect(await eventually { hosted.state.focusedFile != nil })
        let beside = try #require(hosted.state.focusedFile)
        try #require(hosted.state.fileCommands(for: beside).first { $0.title == "Show as Text" }).action()
        let text = try await hosted.waitForEditor(showing: "# Title")
        #expect(hosted.panes.tab?.panes.map(\.route) == [.file("README.md"), .file("README.md", viewer: "text")])
        #expect(hosted.panes.tab?.focusedPaneID != reading)
        // The first pane goes on reading: the one editor is the second pane's.
        #expect(hosted.editors.count == 1)
        #expect(hosted.reads("Title"))
        #expect(!hosted.reads("Added beside it."))

        // What is typed is saved as it ever was, and the reading pane lays the file out again.
        hosted.click(into: text, at: (text.string as NSString).length)
        text.insertText("Added beside it.", replacementRange: text.selectedRange())
        try await hosted.waitForDisk("README.md", toBe: "# Title\nAdded beside it.")
        #expect(await eventually { hosted.reads("Added beside it.") })
        // Still one editor, and the pane it is in is still the one being typed in.
        #expect(hosted.editors.count == 1)
        #expect(hosted.hasCaret(text))
    }

    @Test func theCaretLeavesTheTextWhenAnotherPaneComesIntoUse() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        hosted.click(into: text, at: 0)
        #expect(hosted.window.firstResponder === text)

        hosted.panes.open(.folder(WorkspacePath.root), in: .split(.right))
        try await hosted.waitForCaret(in: text, toBe: false)
        // The file is still showing beside the new pane, with its text as it was.
        #expect(hosted.editor(showing: "one") != nil)
    }

    // MARK: The caret without a click

    @Test func aFileInTheFocusedPaneIsTypedIntoWithNoClick() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)
        // At the start of text that has had no caret.
        #expect(text.selectedRange() == NSRange(location: 0, length: 0))

        try await hosted.type("zero")
        try await hosted.press(Self.return)
        #expect(text.string == "zero\none\ntwo\n")
        try await hosted.waitForDisk("notes.txt", toBe: "zero\none\ntwo\n")
    }

    @Test func thePaneBesideTheFocusedOneIsNotTypedIntoAndMovingFocusMovesTheTyping() async throws {
        let hosted = try await host()
        let notes = try await hosted.waitForEditor(showing: "one")
        let left = try #require(hosted.panes.focusedPane?.id)
        hosted.panes.open(.file("other.txt"), in: .split(.right))
        let other = try await hosted.waitForEditor(showing: "other")
        try await hosted.waitForCaret(in: other)

        try await hosted.type("a")
        #expect(other.string == "aother\n")
        #expect(notes.string == "one\ntwo\n")

        // With the keyboard, to the pane on the left.
        hosted.panes.focusNeighbor(.left)
        try await hosted.waitForCaret(in: notes)
        try await hosted.type("b")
        #expect(notes.string == "bone\ntwo\n")
        #expect(other.string == "aother\n")

        // Stepping to the next pane, which goes around to the right.
        hosted.panes.focusNextPane()
        try await hosted.waitForCaret(in: other)
        // The caret is where it was left.
        #expect(other.selectedRange() == NSRange(location: 1, length: 0))
        try await hosted.type("c")
        #expect(other.string == "acother\n")
        #expect(notes.string == "bone\ntwo\n")

        // As a click anywhere in the left pane does.
        hosted.panes.focus(left)
        try await hosted.waitForCaret(in: notes)
        try await hosted.type("d")
        #expect(notes.string == "bdone\ntwo\n")
        #expect(other.string == "acother\n")

        try await hosted.waitForDisk("notes.txt", toBe: "bdone\ntwo\n")
        try await hosted.waitForDisk("other.txt", toBe: "acother\n")
    }

    @Test func thePaletteTakesTheTypingWhileItIsUpAndTheTextHasItAgainAfter() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)

        hosted.panes.togglePalette()
        let field = try await hosted.waitForEditedField()
        #expect(!hosted.hasCaret(text))
        try await hosted.type("no")
        #expect(field.stringValue == "no")
        #expect(text.string == "one\ntwo\n")

        hosted.panes.dismissPalette()
        try await hosted.waitForCaret(in: text)
        try await hosted.type("yes ")
        #expect(text.string == "yes one\ntwo\n")
        try await hosted.waitForDisk("notes.txt", toBe: "yes one\ntwo\n")
    }

    @Test func aTabsNameKeepsTheTypingWhileItIsEditedAndTheTextHasItAgainAfter() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)

        hosted.panes.beginRenamingTab()
        let field = try await hosted.waitForEditedField()
        #expect(!hosted.hasCaret(text))
        try await hosted.type("x")
        #expect(text.string == "one\ntwo\n")
        #expect(field.stringValue.contains("x"))

        // Focus leaving the field ends the edit, as clicking away does.
        #expect(hosted.window.makeFirstResponder(nil))
        try await hosted.waitForCaret(in: text)
        #expect(hosted.panes.renamingTabID == nil)
        try await hosted.type("y")
        #expect(text.string == "yone\ntwo\n")
    }

    @Test func textThatCannotBeChangedTakesNoCaretAndNoTyping() async throws {
        let hosted = try await host { scratch in
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o444], ofItemAtPath: scratch.url.appending(path: "notes.txt").path(percentEncoded: false)
            )
        }
        let text = try await hosted.waitForEditor(showing: "one")
        #expect(!text.isEditable)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!hosted.hasCaret(text))
        try await hosted.type("x")
        #expect(text.string == "one\ntwo\n")

        // A click still puts the caret in it, to select and copy, and what is typed changes nothing.
        hosted.click(into: text, at: 0)
        try await hosted.type("x")
        #expect(text.string == "one\ntwo\n")
        try await Task.sleep(for: .milliseconds(300))
        #expect(hosted.onDisk("notes.txt") == "one\ntwo\n")
    }

    @Test func textTakesTheCaretWhenItBecomesPossibleToChangeIt() async throws {
        let path: (Scratch) -> String = { $0.url.appending(path: "notes.txt").path(percentEncoded: false) }
        let hosted = try await host { scratch in
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: path(scratch))
        }
        let text = try await hosted.waitForEditor(showing: "one")
        try await Task.sleep(for: .milliseconds(300))
        #expect(!hosted.hasCaret(text))

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path(hosted.scratch))
        hosted.state.workspace?.noteChanges(in: [WorkspacePath.root], rescan: false)
        try await hosted.waitForCaret(in: text)
        #expect(text.isEditable)
        try await hosted.type("x")
        #expect(text.string == "xone\ntwo\n")
    }

    @Test func returnHeldInTheFolderListDoesNotChangeTheFileItOpens() async throws {
        let hosted = try await host(showing: .folder("Drafts"))
        try await hosted.settle()
        for _ in 0..<100 where hosted.state.workspace?.entries(in: "Drafts") == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await hosted.settle()
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .file("Drafts/held.txt"))

        // The key stays down while the file is read and shown, and after the caret is in its text.
        for _ in 0..<5 { try await hosted.press(Self.return, isRepeat: true) }
        let text = try await hosted.waitForEditor(showing: "held")
        for _ in 0..<5 { try await hosted.press(Self.return, isRepeat: true) }
        try await hosted.waitForCaret(in: text)
        for _ in 0..<20 { try await hosted.press(Self.return, isRepeat: true) }
        #expect(text.string == "held\n")
        // Any other key that was held through it is kept out the same way.
        try await hosted.type("x", isRepeat: true)
        #expect(text.string == "held\n")
        try await Task.sleep(for: .milliseconds(300))
        #expect(hosted.onDisk("Drafts/held.txt") == "held\n")

        // The next key pressed is typed, and holding it down goes on typing it.
        try await hosted.type("a")
        try await hosted.type("aa", isRepeat: true)
        try await hosted.press(Self.return)
        try await hosted.press(Self.return, isRepeat: true)
        #expect(text.string == "aaa\n\nheld\n")
        try await hosted.waitForDisk("Drafts/held.txt", toBe: "aaa\n\nheld\n")
    }

    @Test func aKeyPressedBeforeTheCaretWasInTheTextIsNotTypedWhenItArrivesAfter() async throws {
        let hosted = try await host(showing: .folder(WorkspacePath.root))
        try await hosted.settle()
        // Pressed while the file was on its way, and heard of only once it was showing.
        let pressed = ProcessInfo.processInfo.systemUptime
        hosted.panes.open(.file("notes.txt"))
        let text = try await hosted.waitForEditor(showing: "one")
        for _ in 0..<100 where !hosted.hasCaret(text) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(hosted.hasCaret(text))
        try await hosted.type("late", pressedAt: pressed)
        #expect(text.string == "one\ntwo\n")

        // A key pressed now is typed, and after it so is anything.
        try await hosted.type("a")
        try await hosted.type("b", pressedAt: pressed)
        #expect(text.string == "abone\ntwo\n")
    }

    @Test func returnHeldInThePaletteDoesNotChangeTheFileUnderIt() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)
        hosted.panes.togglePalette()
        _ = try await hosted.waitForEditedField()

        // As Return on a command does: the palette goes, with the key still down.
        hosted.panes.dismissPalette()
        try await hosted.waitForCaret(in: text)
        for _ in 0..<10 { try await hosted.press(Self.return, isRepeat: true) }
        #expect(text.string == "one\ntwo\n")
        try await hosted.type("a")
        #expect(text.string == "aone\ntwo\n")
    }

    @Test func switchingTabsMovesTheTypingAndGoingBackToAFileTakesItUpAgain() async throws {
        let hosted = try await host()
        let notes = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: notes)
        let first = try #require(hosted.panes.tab?.id)

        hosted.panes.newTab(.file("other.txt"))
        let other = try await hosted.waitForEditor(showing: "other")
        try await hosted.waitForCaret(in: other)
        try await hosted.type("a")
        #expect(other.string == "aother\n")
        #expect(notes.string == "one\ntwo\n")

        hosted.panes.selectTab(first)
        try await hosted.waitForCaret(in: notes)
        try await hosted.type("b")
        #expect(notes.string == "bone\ntwo\n")
        #expect(other.string == "aother\n")
        try await hosted.waitForDisk("notes.txt", toBe: "bone\ntwo\n")

        // Up to the folder and back to the file, which is shown afresh.
        hosted.panes.open(.folder(WorkspacePath.root))
        try await hosted.settle()
        hosted.panes.goBack()
        let again = try await hosted.waitForEditor(showing: "bone")
        try await hosted.waitForCaret(in: again)
        try await hosted.type("c")
        #expect(again.string == "cbone\ntwo\n")
    }

    @Test func theEditorsFindBarKeepsTheKeyboard() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)

        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        text.performTextFinderAction(item)
        try await Task.sleep(for: .milliseconds(500))
        let responder = try #require(hosted.window.firstResponder as? NSView)
        #expect(responder !== text)
        #expect(responder.isDescendant(of: try #require(text.enclosingScrollView)))
        try await hosted.type("tw")
        #expect(text.string == "one\ntwo\n")
    }

    @Test func aFileOpenedInTheFocusedPaneIsTypedIntoAndSoIsTheOneGoneForwardTo() async throws {
        let hosted = try await host()
        let notes = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: notes)

        // As choosing a file in the palette does.
        hosted.panes.open(.file("other.txt"))
        let other = try await hosted.waitForEditor(showing: "other")
        try await hosted.waitForCaret(in: other)
        try await hosted.type("a")
        #expect(other.string == "aother\n")
        try await hosted.waitForDisk("other.txt", toBe: "aother\n")

        hosted.panes.goBack()
        let back = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: back)
        hosted.panes.goForward()
        let forward = try await hosted.waitForEditor(showing: "aother")
        try await hosted.waitForCaret(in: forward)
        try await hosted.type("b")
        #expect(forward.string == "baother\n")
    }

    @Test func aClickOnAPanesBarPutsTheCaretInItsText() async throws {
        let hosted = try await host()
        let notes = try await hosted.waitForEditor(showing: "one")
        let left = try #require(hosted.panes.focusedPane?.id)
        hosted.panes.open(.file("other.txt"), in: .split(.right))
        let other = try await hosted.waitForEditor(showing: "other")
        try await hosted.waitForCaret(in: other)

        // On the bar above the left pane's text, where there is no button.
        let editor = try #require(notes.enclosingScrollView?.superview)
        let frame = editor.convert(editor.bounds, to: nil)
        let point = NSPoint(x: frame.midX, y: frame.maxY + 18)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: hosted.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            NSApp.sendEvent(event)
        }
        #expect(hosted.panes.focusedPane?.id == left)
        try await hosted.waitForCaret(in: notes)
        try await hosted.type("a")
        #expect(notes.string == "aone\ntwo\n")
        #expect(other.string == "other\n")
    }

    @Test func aKeyboardLeftWithNothingGoesBackToTheText() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)
        hosted.click(into: text, at: 3)

        #expect(hosted.window.makeFirstResponder(nil))
        try await hosted.waitForCaret(in: text)
        #expect(text.selectedRange() == NSRange(location: 3, length: 0))
    }

    @Test func aViewGivenTheKeyboardKeepsItUntilTheWindowComesBackToTheFront() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)

        let view = KeyView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        let accessory = hosted.addToTitleBar(view)
        #expect(hosted.window.makeFirstResponder(view))
        try await Task.sleep(for: .milliseconds(500))
        #expect(hosted.window.firstResponder === view)
        try await hosted.type("x")
        #expect(text.string == "one\ntwo\n")

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: hosted.window)
        try await hosted.waitForCaret(in: text)
        accessory.removeFromParent()
    }

    @Test func textBeingEditedElsewhereInTheWindowKeepsTheKeyboard() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)

        // Stands in for any field that isn't in a pane.
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let accessory = hosted.addToTitleBar(field)
        #expect(hosted.window.makeFirstResponder(field))
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: hosted.window)
        try await Task.sleep(for: .milliseconds(500))
        #expect(field.currentEditor() != nil)
        try await hosted.type("x")
        #expect(field.stringValue == "x")
        #expect(text.string == "one\ntwo\n")

        #expect(hosted.window.makeFirstResponder(nil))
        accessory.removeFromParent()
        try await hosted.waitForCaret(in: text)
    }

    @Test func theKeyboardGoesBetweenAFileAndAConversationWithTheFocus() async throws {
        let office = try await AgentChatTests.Office()
        try office.folder.write("one\n", to: "notes.txt")
        let state = AppState(defaults: nil, home: .shared(office.host))
        await state.ready()
        state.panes.selectWorkspace(office.workspace.id)
        state.panes.open(.file("notes.txt"))
        // A session is running, so the conversation has a field to write in.
        let link = AgentLink { _ in }
        #expect(await office.host.agentConnected(link, folder: office.researcher))

        let hosted = show(state, scratch: office.folder)
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)
        let file = try #require(state.panes.focusedPane?.id)

        // The conversation comes into use, and what is typed is a message.
        state.talkToAgent(in: "researcher")
        let agent = try #require(state.panes.focusedPane?.id)
        let chat = try #require(state.chat(at: "researcher", in: office.workspace.id))
        _ = try await hosted.waitForEditedField()
        #expect(!hosted.hasCaret(text))
        try await hosted.type("a")
        #expect(chat.draft == "a")
        #expect(text.string == "one\n")

        // Back to the file, with the conversation still showing beside it.
        state.panes.focus(file)
        try await hosted.waitForCaret(in: text)
        try await hosted.type("b")
        #expect(text.string == "bone\n")
        #expect(chat.draft == "a")

        // And to the conversation again, where the message goes on.
        state.panes.focus(agent)
        _ = try await hosted.waitForEditedField()
        #expect(!hosted.hasCaret(text))
        try await hosted.type("c")
        #expect(chat.draft == "ac")
        #expect(text.string == "bone\n")
    }

    // MARK: The window's shortcuts with the caret in the text

    @Test func arrowsWithCommandAreTheTextsInAFileThatHasTheCaretWithNoClick() async throws {
        let hosted = try await host(showing: .file("Drafts/held.txt"))
        let text = try await hosted.waitForEditor(showing: "held")
        try await hosted.waitForCaret(in: text)

        try await hosted.press(Self.right, modifiers: .command)
        #expect(text.selectedRange() == NSRange(location: 4, length: 0))
        // ⌘↑ is also Go to Enclosing Folder.
        try await hosted.press(Self.up, modifiers: .command)
        #expect(text.selectedRange() == NSRange(location: 0, length: 0))
        // ⇧⌘→ is also Split Pane Right.
        try await hosted.press(Self.right, modifiers: [.command, .shift])
        #expect(text.selectedRange() == NSRange(location: 0, length: 4))
        try await hosted.press(Self.down, modifiers: .command)
        #expect(text.selectedRange() == NSRange(location: 5, length: 0))
        // ⇧⌘↑ is also Split Pane Up.
        try await hosted.press(Self.up, modifiers: [.command, .shift])
        #expect(text.selectedRange() == NSRange(location: 0, length: 5))

        // None of them got as far as the window's shortcuts, and none changed the text.
        #expect(hosted.window.offered.isEmpty)
        #expect(text.string == "held\n")
    }

    @Test func onlyArrowsWithCommandAreKeptFromTheWindowsShortcutsWhileTheCaretIsInTheText() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)

        // Every shortcut the panes have, and the ones a command answers to without showing.
        let keymap = hosted.panes.configuration.keymap
        var kept: [PaneBuiltInCommand] = []
        var count = 0
        for command in PaneBuiltInCommand.allCases {
            for shortcut in [keymap[command]].compactMap({ $0 }) + keymap[alternates: command] {
                count += 1
                if try await !hosted.isOffered(shortcut) { kept.append(command) }
            }
        }
        #expect(count > 20)
        // Splitting keeps ⌘D to the right and ⇧⌘D below, which are among those that got through.
        #expect(kept == [.splitLeft, .splitRight, .splitUp, .splitDown])

        // Mosaic's own: ⌘↑ goes to the enclosing folder, and ⌘O opens a workspace.
        #expect(try await !hosted.isOffered(KeyboardShortcut(.upArrow, modifiers: .command)))
        #expect(try await hosted.isOffered(KeyboardShortcut("o", modifiers: .command)))

        #expect(text.string == "one\ntwo\n")
    }

    @Test func arrowsWithCommandStayTheWindowsWhereTheTextHasNoCaret() async throws {
        let hosted = try await host { scratch in
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o444], ofItemAtPath: scratch.url.appending(path: "notes.txt").path(percentEncoded: false)
            )
        }
        // A file that can't be changed, with no click in it.
        let text = try await hosted.waitForEditor(showing: "one")
        try await Task.sleep(for: .milliseconds(300))
        #expect(!hosted.hasCaret(text))
        #expect(try await hosted.isOffered(KeyboardShortcut(.upArrow, modifiers: .command)))
        #expect(try await hosted.isOffered(KeyboardShortcut(.rightArrow, modifiers: [.command, .shift])))

        // A file beside the focused pane, whose text has given the caret up.
        hosted.panes.open(.folder(WorkspacePath.root), in: .split(.right))
        try await hosted.settle()
        #expect(try await hosted.isOffered(KeyboardShortcut(.upArrow, modifiers: .command)))
        #expect(try await hosted.isOffered(KeyboardShortcut(.leftArrow, modifiers: [.command, .shift])))
    }

    @Test func takingTheCaretDoesNotScrollTheText() async throws {
        let lines = (1...400).map { "line \($0)" }.joined(separator: "\n")
        let hosted = try await host { scratch in
            try scratch.write(lines, to: "notes.txt")
        }
        let notes = try await hosted.waitForEditor(showing: "line 1")
        try await hosted.waitForCaret(in: notes)
        hosted.panes.open(.file("other.txt"), in: .split(.right))
        let other = try await hosted.waitForEditor(showing: "other")
        try await hosted.waitForCaret(in: other)

        // Scrolled while the other pane is in use, as a scroll wheel does without a click.
        let clip = try #require(notes.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: 2000))
        try await hosted.settle()
        let scrolled = clip.bounds.origin.y
        #expect(scrolled > 1000)

        hosted.panes.focusNeighbor(.left)
        try await hosted.waitForCaret(in: notes)
        #expect(notes.selectedRange() == NSRange(location: 0, length: 0))
        #expect(clip.bounds.origin.y == scrolled)
    }

    @Test func vimModeMakesKeysCommandsInAFileAndColonShowsThePalette() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        try await hosted.waitForCaret(in: text)

        hosted.state.vimMode = true
        try await Task.sleep(for: .milliseconds(100))
        // A line is deleted, and nothing is typed.
        try await hosted.type("dd")
        #expect(text.string == "two\n")
        try await hosted.waitForDisk("notes.txt", toBe: "two\n")

        // Typing, after `i`, is as it is without Vim, until Escape.
        try await hosted.type("izero ")
        try await hosted.press(53)
        try await hosted.type("x")
        #expect(text.string == "zerotwo\n")

        try await hosted.type(":")
        #expect(hosted.panes.isPalettePresented)
        #expect(text.string == "zerotwo\n")
        hosted.panes.togglePalette()
        try await hosted.waitForCaret(in: text)

        hosted.state.vimMode = false
        try await Task.sleep(for: .milliseconds(100))
        try await hosted.type("x")
        #expect(text.string.contains("x"))
    }
}
#endif
