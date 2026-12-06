#if os(macOS)
import AppKit
import NoahCore
import NoahProtocol
import PaneKit
import SwiftUI
import Testing

@testable import NoahKit

/// The Text viewer in a window: a file in a pane's editor, typed into and saved, with the window's own
/// shortcuts beside it.
@MainActor
@Suite(.serialized) struct TextViewerTests {

    static let left: UInt16 = 123
    static let up: UInt16 = 126

    @MainActor
    struct Hosted {
        let state: AppState
        let window: NSWindow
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

        /// Sends a key down the way the app does, which is where the editor picks up the keys it claims.
        func press(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags) async throws {
            let characters = [TextViewerTests.left: "\u{F702}", TextViewerTests.up: "\u{F700}"][keyCode] ?? ""
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers.union([.numericPad, .function]),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
            ))
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A window on a workspace with a text file and a Markdown file, the text file showing in one pane.
    func host() async throws -> Hosted {
        _ = NSApplication.shared
        let scratch = try Scratch()
        try scratch.write("one\ntwo\n", to: "notes.txt")
        try scratch.write("# Title\n", to: "README.md")

        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        state.panes.open(.file("notes.txt"))
        let window = FolderKeyRoutingTests.QuietWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AppRoot().environment(state))
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.orderFront(nil)
        window.makeKey()
        return Hosted(state: state, window: window, scratch: scratch)
    }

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
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        hosted.click(into: text, at: 0)
        text.insertText("zero\n", replacementRange: text.selectedRange())

        // Before the save that follows a pause in typing.
        hosted.panes.open(.folder(WorkspacePath.root))
        try await hosted.waitForDisk("notes.txt", toBe: "zero\none\ntwo\n")
    }

    @Test func markdownIsEditedWhenItIsShownAsText() async throws {
        let hosted = try await host()
        hosted.state.viewerChoices = [FileType.markdown.id: "text"]
        hosted.panes.open(.file("README.md"))
        let text = try await hosted.waitForEditor(showing: "# Title")

        hosted.click(into: text, at: (text.string as NSString).length)
        text.insertText("- one", replacementRange: text.selectedRange())
        // Return goes on with the list.
        text.insertText("\n", replacementRange: text.selectedRange())
        text.insertText("two", replacementRange: text.selectedRange())
        try await hosted.waitForDisk("README.md", toBe: "# Title\n- one\n- two")
    }

    @Test func theArrowKeysWithCommandMoveThroughTheTextWhileTheCaretIsInIt() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        let end = (text.string as NSString).length
        hosted.click(into: text, at: end)

        // ⌘↑ is also Go to Enclosing Folder, which gives way.
        try await hosted.press(Self.up, modifiers: .command)
        #expect(text.selectedRange() == NSRange(location: 0, length: 0))
        #expect(hosted.panes.focusedPane?.route == .file("notes.txt"))

        // ⇧⌘← is also Split Left.
        hosted.click(into: text, at: 3)
        try await hosted.press(Self.left, modifiers: [.command, .shift])
        #expect(text.selectedRange() == NSRange(location: 0, length: 3))
        #expect(hosted.panes.tab?.panes.count == 1)
    }

    @Test func theCaretLeavesTheTextWhenAnotherPaneComesIntoUse() async throws {
        let hosted = try await host()
        let text = try await hosted.waitForEditor(showing: "one")
        hosted.click(into: text, at: 0)
        #expect(hosted.window.firstResponder === text)

        hosted.panes.open(.folder(WorkspacePath.root), in: .split(.right))
        for _ in 0..<40 where hosted.window.firstResponder === text {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(hosted.window.firstResponder !== text)
        // The file is still showing beside the new pane, with its text as it was.
        #expect(hosted.editor(showing: "one") != nil)
    }
}
#endif
