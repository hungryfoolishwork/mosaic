import Foundation
import NoahCore
import NoahProtocol
import PaneKit
import SwiftUI
import Testing

@testable import NoahKit

@Suite struct FolderSelectionTests {

    /// Files in a folder called Books, in the order given.
    static func entries(_ names: String...) -> [FileEntry] {
        names.map { FileEntry(path: WorkspacePath.join("Books", $0), kind: .file) }
    }

    /// A pane's history after opening each route in turn.
    static func history(_ routes: Route...) -> PaneHistory<Route> {
        var history = PaneHistory<Route>()
        routes.forEach { history.push($0) }
        return history
    }

    // MARK: Moving

    @Test func fromNothingDownPicksTheFirstRowAndUpTheLast() {
        let entries = Self.entries("a", "b", "c")

        var selection = FolderSelection()
        selection.move(by: 1, in: entries)
        #expect(selection.path == "Books/a")

        selection = FolderSelection()
        selection.move(by: -1, in: entries)
        #expect(selection.path == "Books/c")
    }

    @Test func movingGoesOneRowAtATimeAndStopsAtEitherEnd() {
        let entries = Self.entries("a", "b", "c")
        var selection = FolderSelection(path: "Books/a")

        selection.move(by: 1, in: entries)
        #expect(selection.path == "Books/b")
        selection.move(by: 1, in: entries)
        #expect(selection.path == "Books/c")
        selection.move(by: 1, in: entries)
        #expect(selection.path == "Books/c")

        selection.move(by: -1, in: entries)
        selection.move(by: -1, in: entries)
        #expect(selection.path == "Books/a")
        selection.move(by: -1, in: entries)
        #expect(selection.path == "Books/a")
    }

    @Test func movingInAnEmptyFolderSelectsNothing() {
        var selection = FolderSelection()
        selection.move(by: 1, in: [])
        #expect(selection.path == nil)
    }

    @Test func aSelectionThatIsNotListedCountsAsNothing() {
        var selection = FolderSelection(path: "Books/gone")
        selection.move(by: 1, in: Self.entries("a", "b"))
        #expect(selection.path == "Books/a")
    }

    // MARK: The listing changing

    @Test func anItemThatIsStillListedStaysSelectedWhereverItMovesTo() {
        var selection = FolderSelection(path: "Books/b")
        selection.follow(Self.entries("0", "1", "a", "b"), from: Self.entries("a", "b", "c"))
        #expect(selection.path == "Books/b")

        // The next move starts from where the item is now.
        selection.move(by: -1, in: Self.entries("0", "1", "a", "b"))
        #expect(selection.path == "Books/a")
    }

    @Test func whenTheSelectedItemGoesTheSelectionFallsToTheOneBelow() {
        var selection = FolderSelection(path: "Books/b")
        selection.follow(Self.entries("a", "c"), from: Self.entries("a", "b", "c"))
        #expect(selection.path == "Books/c")
    }

    @Test func whenTheLastItemGoesTheSelectionFallsToTheOneAbove() {
        var selection = FolderSelection(path: "Books/c")
        selection.follow(Self.entries("a", "b"), from: Self.entries("a", "b", "c"))
        #expect(selection.path == "Books/b")
    }

    @Test func theSelectionFallsPastNeighborsThatWentAtTheSameTime() {
        var selection = FolderSelection(path: "Books/b")
        selection.follow(Self.entries("a", "new", "e"), from: Self.entries("a", "b", "c", "d", "e"))
        #expect(selection.path == "Books/e")

        selection = FolderSelection(path: "Books/d")
        selection.follow(Self.entries("a", "new"), from: Self.entries("a", "b", "c", "d", "e"))
        #expect(selection.path == "Books/a")
    }

    @Test func whenNothingOfTheOldListingIsLeftTheSelectionStaysOnItsRow() {
        // As when the only item in a folder is renamed.
        var selection = FolderSelection(path: "Books/b")
        selection.follow(Self.entries("x", "y", "z"), from: Self.entries("a", "b"))
        #expect(selection.path == "Books/y")

        selection = FolderSelection(path: "Books/b")
        selection.follow(Self.entries("x"), from: Self.entries("a", "b"))
        #expect(selection.path == "Books/x")
    }

    @Test func whenTheFolderEmptiesNothingIsSelected() {
        var selection = FolderSelection(path: "Books/b")
        selection.follow([], from: Self.entries("a", "b"))
        #expect(selection.path == nil)
    }

    @Test func anItemThatWasNeverListedIsNotSelected() {
        // As when the folder the pane came back from has since been deleted.
        var selection = FolderSelection(path: "Books/gone")
        selection.follow(Self.entries("a", "b"), from: [])
        #expect(selection.path == nil)
    }

    @Test func nothingSelectedStaysNothing() {
        var selection = FolderSelection()
        selection.follow(Self.entries("a"), from: Self.entries("a", "b"))
        #expect(selection.path == nil)
    }

    // MARK: Arriving

    @Test func goingBackSelectsTheItemJustLeft() {
        var history = Self.history(.folder("Books"), .folder("Books/World Brain"))
        history.goBack()
        #expect(FolderSelection(arrivingIn: "Books", history: history).path == "Books/World Brain")

        history = Self.history(.folder("Books"), .file("Books/Notes.md"))
        history.goBack()
        #expect(FolderSelection(arrivingIn: "Books", history: history).path == "Books/Notes.md")
    }

    @Test func goingBackToTheTopOfTheWorkspaceSelectsTheItemJustLeft() {
        var history = Self.history(.folder(""), .folder("Books"))
        history.goBack()
        #expect(FolderSelection(arrivingIn: "", history: history).path == "Books")
    }

    @Test func openingAParentSelectsTheChildItCameFrom() {
        let history = Self.history(.file("Books/World Brain/Forward.md"), .folder("Books/World Brain"))
        #expect(FolderSelection(arrivingIn: "Books/World Brain", history: history).path == "Books/World Brain/Forward.md")
    }

    @Test func openingAFolderFurtherUpSelectsTheChildThatLeadsBackDown() {
        var history = Self.history(.file("Books/World Brain/Forward.md"), .folder("Books"))
        #expect(FolderSelection(arrivingIn: "Books", history: history).path == "Books/World Brain")

        history = Self.history(.file("Books/World Brain/Forward.md"), .folder(""))
        #expect(FolderSelection(arrivingIn: "", history: history).path == "Books")
    }

    @Test func openingAFolderFromTheOneThatHoldsItSelectsNothing() {
        let history = Self.history(.folder("Books"), .folder("Books/World Brain"))
        #expect(FolderSelection(arrivingIn: "Books/World Brain", history: history).path == nil)
    }

    @Test func goingForwardIntoAFolderSelectsWhatWasOpenedFromItBefore() {
        var history = Self.history(.folder("Books"), .folder("Books/World Brain"), .file("Books/World Brain/Forward.md"))
        history.goBack()
        history.goBack()
        history.goForward()
        #expect(FolderSelection(arrivingIn: "Books/World Brain", history: history).path == "Books/World Brain/Forward.md")
    }

    @Test func theStepAheadIsLookedAtBeforeTheStepBehind() {
        var history = Self.history(.folder("Books/Old"), .folder("Books"), .folder("Books/New"))
        history.goBack()
        #expect(FolderSelection(arrivingIn: "Books", history: history).path == "Books/New")
    }

    @Test func arrivingFromSomewhereElseSelectsNothing() {
        #expect(FolderSelection(arrivingIn: "Books", history: Self.history(.folder("Books"))).path == nil)
        #expect(FolderSelection(arrivingIn: "Books", history: PaneHistory()).path == nil)
        #expect(FolderSelection(arrivingIn: "Books", history: Self.history(.settings, .folder("Books"))).path == nil)
        #expect(FolderSelection(arrivingIn: "Books", history: Self.history(.folder("Meetings/Weekly"), .folder("Books"))).path == nil)
        // A name that only starts the same is a different folder.
        #expect(FolderSelection(arrivingIn: "Books", history: Self.history(.folder("Bookshelf/Top"), .folder("Books"))).path == nil)
    }

    @Test func aChildIsTheItemDirectlyInsideAFolderThatHoldsAPath() {
        #expect(WorkspacePath.child(of: "", containing: "Books/World Brain/Forward.md") == "Books")
        #expect(WorkspacePath.child(of: "Books", containing: "Books/World Brain/Forward.md") == "Books/World Brain")
        #expect(WorkspacePath.child(of: "Books", containing: "Books/Notes.md") == "Books/Notes.md")
        #expect(WorkspacePath.child(of: "Books", containing: "Books") == nil)
        #expect(WorkspacePath.child(of: "Books/World Brain", containing: "Books") == nil)
        #expect(WorkspacePath.child(of: "Books", containing: "Meetings/Weekly.md") == nil)
        #expect(WorkspacePath.child(of: "", containing: "") == nil)
    }
}

#if os(macOS)
import AppKit

/// Puts the app's window content in a window that is never shown and presses keys in it, to see which folder
/// list answers. Return opening a row is how a test sees what the arrows selected.
///
/// The window is never the key window, so this shows where a key goes once it has arrived, not that the
/// system sends keys to the window. It is serialized because each test waits on the main actor, where the
/// others would otherwise run in between.
@MainActor
@Suite(.serialized) struct FolderKeyRoutingTests {

    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let `return`: UInt16 = 36

    /// A window that takes no key down, and is where the app sends one that no list took.
    ///
    /// The app passes such a key to the event's window only when that window is ordered in and has been asked
    /// to be key. For any other it plays the alert sound instead, once for each such key in a test run. So the
    /// window is ordered in, off every screen, and the key stops here: nothing in the window acts on it.
    final class QuietWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

        override func sendEvent(_ event: NSEvent) {
            if event.type != .keyDown { super.sendEvent(event) }
        }

        /// With no key window, the app offers a shortcut to every window in turn, and the windows of other
        /// tests are still about. Only the window a key was sent to answers.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            event.window === self && super.performKeyEquivalent(with: event)
        }
    }

    @MainActor
    struct Hosted {
        let state: AppState
        let window: NSWindow
        let scratch: Scratch

        var panes: PaneStore<Route> { state.panes }

        /// Sends a key down to the window the way the app does, which is where the list picks it up.
        func press(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false) async throws {
            // What the system sends for each key. Arrow keys always carry these two flags.
            let isArrow = keyCode != FolderKeyRoutingTests.return
            let characters = [FolderKeyRoutingTests.up: "\u{F700}", FolderKeyRoutingTests.down: "\u{F701}"][keyCode] ?? "\r"
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers.union(isArrow ? [.numericPad, .function] : []),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: keyCode
            ))
            // Another suite's window may have asked to be key since this one did, and the app plays the
            // alert sound for a key sent to a window that wasn't the last to ask.
            window.makeKey()
            NSApp.sendEvent(event)
            try await settle()
        }

        /// Lets SwiftUI catch up with a change.
        func settle() async throws {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }

        /// Waits until this many folder lists have been read and are showing, hidden tabs included.
        func waitForLists(_ count: Int) async throws {
            try await settle()
            for _ in 0..<100 where lists != count {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(lists == count)
            try await settle()
        }

        /// Waits until a text field in the window is being edited, or until none is.
        func waitForEditing(_ isEditing: Bool) async throws {
            try await settle()
            for _ in 0..<100 where self.isEditing != isEditing {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(self.isEditing == isEditing)
            try await settle()
        }

        private var isEditing: Bool {
            (window.firstResponder as? NSTextView)?.isEditable == true
        }

        /// The folder lists in the window, counted by the views that listen for their keys.
        private var lists: Int {
            func count(in view: NSView) -> Int {
                (String(reflecting: type(of: view)).hasSuffix("FolderKeyMonitor.MonitorView") ? 1 : 0) + view.subviews.map(count).reduce(0, +)
            }
            return window.contentView.map(count) ?? 0
        }
    }

    /// A window on a workspace with two folders and a file at the top, showing the top of the workspace in one
    /// pane.
    func host() async throws -> Hosted {
        _ = NSApplication.shared
        let scratch = try Scratch()
        try scratch.write("", to: "Alpha/One.md")
        try scratch.write("", to: "Alpha/Two.md")
        try scratch.write("", to: "Beta/Three.md")
        try scratch.write("", to: "Notes.md")

        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let window = QuietWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AppRoot().environment(state))
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.orderFront(nil)
        window.makeKey()
        let hosted = Hosted(state: state, window: window, scratch: scratch)
        try await hosted.waitForLists(1)
        return hosted
    }

    @Test func downThenReturnOpensTheFirstRowWithoutAClick() async throws {
        let hosted = try await host()
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder("Alpha"))
    }

    @Test func upFromNothingPicksTheLastRowAndTheArrowsStopAtTheEnds() async throws {
        let hosted = try await host()
        try await hosted.press(Self.up)
        try await hosted.press(Self.down)
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .file("Notes.md"))
    }

    @Test func returnWithNothingSelectedDoesNothing() async throws {
        let hosted = try await host()
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder(""))
    }

    @Test func holdingReturnOpensOneItem() async throws {
        let hosted = try await host()
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        try await hosted.waitForLists(1)
        try await hosted.press(Self.down)
        try await hosted.press(Self.return, isRepeat: true)
        #expect(hosted.panes.focusedPane?.route == .folder("Alpha"))
    }

    @Test func aNewFolderStartsWithNothingSelectedAndGoingBackSelectsTheFolderJustLeft() async throws {
        let hosted = try await host()
        try await hosted.press(Self.down)
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder("Beta"))
        try await hosted.waitForLists(1)

        // Nothing is selected on the way in, so Return waits for an arrow.
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder("Beta"))

        hosted.panes.goBack()
        try await hosted.waitForLists(1)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder("Beta"))

        // The same from the breadcrumb, which opens the parent as a new step.
        hosted.panes.open(.folder(""))
        try await hosted.waitForLists(1)
        try await hosted.press(Self.up)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder("Alpha"))
    }

    @Test func onlyTheFocusedPaneAnswers() async throws {
        let hosted = try await host()
        let left = try #require(hosted.panes.focusedPane?.id)
        hosted.panes.open(.folder("Beta"), in: .split(.right))
        let right = try #require(hosted.panes.focusedPane?.id)
        try await hosted.waitForLists(2)

        // Both panes list a folder. Focus goes to the older one first and then to the newer, so neither passes
        // by being the first or the last to hear of a key.
        hosted.panes.focusNeighbor(.left)
        try await hosted.settle()
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.tab?.pane(left)?.route == .folder("Alpha"))
        #expect(hosted.panes.tab?.pane(right)?.route == .folder("Beta"))
        try await hosted.waitForLists(2)

        // Moving focus with the keyboard moves which list answers. The first Down there selects its first row,
        // so the Down pressed before went to the other list alone.
        hosted.panes.focusNeighbor(.right)
        try await hosted.settle()
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.tab?.pane(right)?.route == .file("Beta/Three.md"))
        #expect(hosted.panes.tab?.pane(left)?.route == .folder("Alpha"))
    }

    @Test func leavingAnEmptyPaneForAFolderLetsItsListAnswer() async throws {
        let hosted = try await host()
        let left = try #require(hosted.panes.focusedPane?.id)
        // The new pane is empty and focused, and its palette's field takes the keyboard.
        hosted.panes.split(.right)
        try await hosted.waitForEditing(true)

        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.tab?.pane(left)?.route == .folder(""))

        hosted.panes.focusNeighbor(.left)
        try await hosted.waitForEditing(false)
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.tab?.pane(left)?.route == .folder("Alpha"))
    }

    @Test func renamingATabKeepsTheKeysUntilItEnds() async throws {
        let hosted = try await host()
        hosted.panes.beginRenamingTab()
        try await hosted.waitForEditing(true)

        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder(""))

        // Focus leaving the field ends the edit, as clicking away does.
        #expect(hosted.window.makeFirstResponder(nil))
        try await hosted.waitForEditing(false)
        #expect(hosted.panes.renamingTabID == nil)
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder("Alpha"))
    }

    @Test func switchingTabsMovesWhichListAnswers() async throws {
        let hosted = try await host()
        let first = try #require(hosted.panes.tab)
        hosted.panes.newTab(.folder("Alpha"))
        let second = try #require(hosted.panes.tab)
        try await hosted.waitForLists(2)

        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.workspace?.tab(second.id)?.focusedPane?.route == .file("Alpha/One.md"))
        #expect(hosted.panes.workspace?.tab(first.id)?.focusedPane?.route == .folder(""))

        hosted.panes.selectTab(first.id)
        try await hosted.waitForLists(1)
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.workspace?.tab(first.id)?.focusedPane?.route == .folder("Alpha"))
    }

    @Test func thePaletteKeepsTheKeysWhileItIsUpAndTheListAnswersAgainAfter() async throws {
        let hosted = try await host()
        hosted.panes.togglePalette()
        try await hosted.settle()
        #expect(hosted.panes.isPalettePresented)

        try await hosted.press(Self.down)
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder(""))

        // The arrows pressed under the palette moved nothing, so this Down selects the first row.
        hosted.panes.dismissPalette()
        try await hosted.settle()
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder("Alpha"))
    }

    @Test func textBeingEditedInTheWindowKeepsItsKeys() async throws {
        let hosted = try await host()
        // Stands in for a field such as a tab's name while it is being renamed.
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        hosted.window.contentView?.addSubview(field)
        #expect(hosted.window.makeFirstResponder(field))
        #expect((hosted.window.firstResponder as? NSTextView)?.isEditable == true)

        try await hosted.press(Self.down)
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder(""))

        #expect(hosted.window.makeFirstResponder(nil))
        field.removeFromSuperview()
        try await hosted.press(Self.down)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder("Alpha"))
    }

    @Test(arguments: [NSEvent.ModifierFlags.command, .option, .control, .shift, [.command, .option], [.command, .shift]])
    func aKeyHeldWithAModifierIsLeftAlone(modifiers: NSEvent.ModifierFlags) async throws {
        let hosted = try await host()
        let tabs = hosted.panes.workspace?.tabs
        try await hosted.press(Self.down, modifiers: modifiers)
        try await hosted.press(Self.up, modifiers: modifiers)
        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .folder(""))

        try await hosted.press(Self.down)
        try await hosted.press(Self.return, modifiers: modifiers)
        #expect(hosted.panes.focusedPane?.route == .folder(""))
        // Nothing else in the window ran on the list's behalf either.
        #expect(hosted.panes.workspace?.tabs == tabs)
    }

    @Test func theSelectionKeepsItsPlaceWhenTheFolderChangesOnDisk() async throws {
        let hosted = try await host()
        let files = try #require(hosted.state.workspace)
        try await hosted.press(Self.down)
        try await hosted.press(Self.down)

        // The selected folder goes, and a new one sorts in above where it was.
        try FileManager.default.removeItem(at: hosted.scratch.url.appending(path: "Beta"))
        try hosted.scratch.write("", to: "Aardvark/Four.md")
        files.noteChanges(in: [WorkspacePath.root], rescan: false)
        try await Task.sleep(for: .milliseconds(500))

        try await hosted.press(Self.return)
        #expect(hosted.panes.focusedPane?.route == .file("Notes.md"))
    }
}
#endif
