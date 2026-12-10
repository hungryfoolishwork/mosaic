#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import PaneKit

/// The command palette in a window, under the keys and the pointer: the row return runs and Tab completes to
/// is the row that is selected when the key is pressed, however it came to be selected.
///
/// Every key here is a key down sent the way the app sends one, and handed on by the window itself
/// (`KeyWindow`). That is what gets an arrow key and Tab as far as the field's `onKeyPress`: SwiftUI takes
/// those from inside `NSWindow.sendEvent`, so a key given straight to the first responder's `keyDown(with:)`
/// types and submits but is never an arrow key to the palette. The pointer is the hosting view's own tracking
/// area being told the pointer came in (`Hosted.point(at:)`).
///
/// The window is never the key window, so this shows what the palette does with a key once it has arrived,
/// not that the system sends the key to the palette.
@MainActor
@Suite(.serialized) struct PaneCommandPaletteKeyTests {

    /// A window off the screen that does with a key down what a key window does, short of running a shortcut
    /// or playing the alert sound for a key nothing took.
    final class KeyWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

        override func sendEvent(_ event: NSEvent) {
            // A key pressed in another test's window, which ran at the same time, is not for this one.
            guard event.type != .keyDown || event.window === self else { return }
            super.sendEvent(event)
        }

        /// With no key window, the app offers a shortcut to every window in turn before it sends the key
        /// anywhere. None is run here.
        override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

        /// Where a key nothing took ends up. The window would play the alert sound for it.
        override func keyDown(with event: NSEvent) {}
    }

    /// What a palette under test lists, which can change with no key pressed, and what it was made to run.
    @MainActor
    @Observable final class Shelf {
        /// The rows' titles, which are their IDs too.
        var titles: [String]
        var promptID: String?
        var ran: [String] = []

        init(_ titles: [String], promptID: String? = nil) {
            self.titles = titles
            self.promptID = promptID
        }

        /// A row for each title. Each is suggested, so a palette in an empty tab or pane lists it, and stands
        /// for its title and a "/", which is what Tab completes to.
        var rows: [PaneCommand] {
            titles.map { title in
                var row = PaneCommand(id: title, title: title, isSuggested: true) { self.ran.append(title) }
                row.completion = title + "/"
                return row
            }
        }

        /// The rows, and after them a command whose prompt offers the rows as its choices (`pick`) and one
        /// whose prompt searches for them and completes (`find`). The first of the two is suggested, so an
        /// empty tab or pane lists it after the rows.
        var sections: [PaneCommandSection] {
            let rows = rows
            return [
                PaneCommandSection(commands: rows),
                PaneCommandSection("More", commands: [
                    PaneCommand(id: "pick", title: "Pick", isSuggested: true) {
                        PaneCommandPrompt(sections: [PaneCommandSection(commands: rows)])
                    },
                    PaneCommand(id: "find", title: "Find") {
                        PaneCommandPrompt(placeholder: "Title", search: { self.found($0) }, completes: true)
                    },
                ]),
            ]
        }

        /// What the search finds: the rows whose titles have the text in them, in the order they are listed.
        func found(_ typed: String) -> [PaneCommandSection] {
            let rows = rows.filter { typed.isEmpty || $0.title.localizedCaseInsensitiveContains(typed) }
            return rows.isEmpty ? [] : [PaneCommandSection(commands: rows)]
        }
    }

    /// The palette at the top of the window, listing what the shelf has.
    struct Palette: View {
        let shelf: Shelf
        let placement: PaneCommandPalette.Placement

        var body: some View {
            PaneCommandPalette(
                sections: shelf.sections, placeholder: "Search", placement: placement,
                promptID: Binding { shelf.promptID } set: { shelf.promptID = $0 }, refusal: .constant(nil),
                onSubmit: { _, _ in false }, onDismiss: {}
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
        }
    }

    /// A key the palette answers.
    enum Key {
        case down, up, tab, `return`, delete

        var code: UInt16 {
            switch self {
            case .down: 125
            case .up: 126
            case .tab: 48
            case .return: 36
            case .delete: 51
            }
        }

        var characters: String {
            switch self {
            case .down: "\u{F701}"
            case .up: "\u{F700}"
            case .tab: "\t"
            case .return: "\r"
            case .delete: "\u{7F}"
            }
        }

        /// The flags the system sends with the key. An arrow key always carries these two.
        var flags: NSEvent.ModifierFlags {
            switch self {
            case .down, .up: [.numericPad, .function]
            case .tab, .return, .delete: []
            }
        }
    }

    @MainActor
    struct Hosted {
        let shelf: Shelf
        let window: KeyWindow
        let field: NSTextField

        /// Lets SwiftUI catch up with a change.
        func settle() async throws {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
        }

        /// Gives the palette's field the typing back when another suite's window took it, with the caret at
        /// the end as it was. SwiftUI has one field editor for every window in the process, and a window
        /// that isn't the key window doesn't take it back.
        func resume() {
            guard field.currentEditor() == nil else { return }
            window.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }

        /// Sends a key down the way the app does, and returns as soon as the window has dealt with it,
        /// before SwiftUI has drawn anything the key changed.
        func send(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ))
            resume()
            // The app hands a key to the window that was last asked to be key. Another suite's window may
            // have asked since this one did.
            window.makeKey()
            NSApp.sendEvent(event)
        }

        func send(_ key: Key) throws {
            try send(key.characters, code: key.code, flags: key.flags)
        }

        /// Presses a key, and lets the palette draw what it changed.
        func press(_ key: Key) async throws {
            try send(key)
            try await settle()
        }

        /// Presses the key for each character in turn. The text goes by the characters, so every letter can
        /// come from one key.
        func type(_ characters: String) async throws {
            for character in characters {
                try send(String(character))
            }
            try await settle()
        }

        /// Puts the pointer over a row, counted from the first, of a palette shown on its own
        /// (`host(_:placement:)`) whose first section has no title.
        func point(at row: Int) async throws {
            let host = try #require(window.contentView)
            // From the top of the palette: 8 around it, the field's 32, 8 below the field, 4 above the rows,
            // and 24 for each row.
            let place = NSPoint(x: host.bounds.midX, y: host.bounds.height - (52 + 24 * CGFloat(row) + 12))
            for area in host.trackingAreas {
                let entered = try #require(NSEvent.enterExitEvent(
                    with: .mouseEntered, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil
                ))
                (area.owner as? NSResponder)?.mouseEntered(with: entered)
            }
            let moved = try #require(NSEvent.mouseEvent(
                with: .mouseMoved, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ))
            host.mouseMoved(with: moved)
            try await settle()
        }
    }

    /// A window on a palette that lists what `shelf` has, with the keyboard in its field.
    func host(_ shelf: Shelf, placement: PaneCommandPalette.Placement = .floating) async throws -> Hosted {
        try await show(Palette(shelf: shelf, placement: placement), listing: shelf)
    }

    /// A window on a store's tabs and panes, whose palettes list what the shelf has after the store's own
    /// commands. The first palette in the window has the keyboard in its field.
    func host(_ store: PaneStore<String>, listing shelf: Shelf) async throws -> Hosted {
        let panes = PanesView(store, commands: { shelf.sections }) {
            PaneDescription($0)
        } content: { context in
            Text(context.route).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        return try await show(panes, listing: shelf)
    }

    private func show(_ view: some View, listing shelf: Shelf) async throws -> Hosted {
        _ = NSApplication.shared
        // The window of the test before is put away, with everything in it that listens for keys.
        Self.window?.contentView = nil
        Self.window?.close()

        let window = KeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.orderFront(nil)
        window.makeKey()
        Self.window = window

        // The palette's field is the only text field in the window.
        func find(in view: NSView) -> NSTextField? {
            (view as? NSTextField) ?? view.subviews.lazy.compactMap(find).first
        }
        for _ in 0..<100 where window.contentView.flatMap(find) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let hosted = Hosted(shelf: shelf, window: window, field: try #require(window.contentView.flatMap(find)))
        try await hosted.settle()
        hosted.resume()
        try await hosted.settle()
        return hosted
    }

    /// The window of the test that is running, or of the one that ran last.
    private static var window: NSWindow?

    nonisolated static let placements: [PaneCommandPalette.Placement] = [.floating, .tab, .pane]

    // MARK: Return

    @Test(arguments: placements)
    func returnRunsTheRowAnArrowKeyChoseWithNothingTyped(in placement: PaneCommandPalette.Placement) async throws {
        let shelf = Shelf(["One", "Two", "Three"])
        let hosted = try await host(shelf, placement: placement)

        // With nothing typed no row is selected, so return has nothing to run.
        try await hosted.press(.return)
        #expect(shelf.ran == [])

        // One press of return, as soon as a row is chosen.
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == ["One"])
    }

    @Test(arguments: placements)
    func returnRunsTheRowAnArrowKeyChoseAndNotTheBestMatch(in placement: PaneCommandPalette.Placement) async throws {
        let shelf = Shelf(["Tone", "Toner", "Tonic"])
        let hosted = try await host(shelf, placement: placement)
        let listed = PaneCommandFilter.results(in: shelf.sections, matching: "t").flatMap(\.commands).map(\.id)
        try #require(listed.count == 3)

        // Typing selects the best match, and down moves on from it.
        try await hosted.type("t")
        #expect(hosted.field.stringValue == "t")
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == [listed[1]])
    }

    @Test func returnRunsTheBestMatchWhenNoRowWasChosen() async throws {
        let shelf = Shelf(["Tone", "Toner", "Tonic"])
        let hosted = try await host(shelf)
        let listed = PaneCommandFilter.results(in: shelf.sections, matching: "to").flatMap(\.commands).map(\.id)

        try await hosted.type("to")
        try await hosted.press(.return)
        #expect(shelf.ran == [listed[0]])
    }

    @Test func typingAfterARowWasChosenGoesBackToTheBestMatch() async throws {
        let shelf = Shelf(["Tone", "Toner", "Tonic"])
        let hosted = try await host(shelf)
        let listed = PaneCommandFilter.results(in: shelf.sections, matching: "to").flatMap(\.commands).map(\.id)
        try #require(listed.count == 3)

        // The row the arrow keys chose is still listed after the next letter, and is no longer the one.
        try await hosted.type("t")
        try await hosted.press(.down)
        try await hosted.press(.down)
        try await hosted.type("o")
        #expect(hosted.field.stringValue == "to")
        try await hosted.press(.return)
        #expect(shelf.ran == [listed[0]])
    }

    @Test func returnRunsTheRowThePointerIsOver() async throws {
        let shelf = Shelf(["One", "Two", "Three"])
        let hosted = try await host(shelf)

        try await hosted.point(at: 1)
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two"])

        // The arrow keys move on from the row the pointer chose.
        try await hosted.point(at: 0)
        try await hosted.press(.down)
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two", "Three"])
    }

    @Test func returnRunsARowThatCameWithNoKeyPressed() async throws {
        let shelf = Shelf(["One", "Two"])
        let hosted = try await host(shelf, placement: .pane)

        // As when a folder's files are listed a moment after the palette is.
        shelf.titles = ["One", "Two", "Three"]
        try await hosted.settle()
        for _ in 0..<3 {
            try await hosted.press(.down)
        }
        try await hosted.press(.return)
        #expect(shelf.ran == ["Three"])
    }

    // MARK: The arrow keys

    @Test func eachArrowKeyMovesOnFromTheRowTheLastOneChose() async throws {
        let shelf = Shelf(["One", "Two", "Three"])
        let hosted = try await host(shelf)

        try await hosted.press(.down)
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two"])

        // Running a row leaves none chosen. Up then takes the last row, which is the second of the two
        // commands listed after the shelf's rows, and stops at the first.
        for _ in 0..<3 {
            try await hosted.press(.up)
        }
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two", "Three"])
        for _ in 0..<8 {
            try await hosted.press(.up)
        }
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two", "Three", "One"])
    }

    @Test func keysPressedBeforeThePaletteIsDrawnAgainEachCount() async throws {
        let shelf = Shelf(["One", "Two", "Three"])
        let hosted = try await host(shelf)

        // As fast as a held key repeats, or faster: the second arrow and return arrive with the palette
        // still drawn as it was before the first.
        try hosted.send(.down)
        try hosted.send(.down)
        try hosted.send(.return)
        try await hosted.settle()
        #expect(shelf.ran == ["Two"])
    }

    @Test func returnRunsItsRowBeforeTheNextKeyIsDealtWith() async throws {
        let shelf = Shelf(["One", "Two", "Three"])
        let hosted = try await host(shelf)

        // Running a row leaves none chosen, so the second down starts again from the top.
        try hosted.send(.down)
        try hosted.send(.return)
        try hosted.send(.down)
        try hosted.send(.return)
        try await hosted.settle()
        #expect(shelf.ran == ["One", "One"])
    }

    @Test func anArrowKeyPressedRightAfterALetterKeepsWhatItChose() async throws {
        let shelf = Shelf(["Tone", "Toner", "Tonic"])
        let hosted = try await host(shelf)
        let listed = PaneCommandFilter.results(in: shelf.sections, matching: "t").flatMap(\.commands).map(\.id)

        // The palette has yet to be drawn with the letter when down arrives.
        try hosted.send("t")
        try hosted.send(.down)
        try await hosted.settle()
        try await hosted.press(.return)
        #expect(shelf.ran == [listed[1]])
    }

    @Test func aChosenRowDoesNotComeBackWithTheTextItWasChosenIn() async throws {
        let shelf = Shelf(["Tone", "Toner", "Tonic"])
        let hosted = try await host(shelf)
        let listed = PaneCommandFilter.results(in: shelf.sections, matching: "t").flatMap(\.commands).map(\.id)

        try await hosted.type("t")
        try await hosted.press(.down)
        try await hosted.type("o")
        try await hosted.press(.delete)
        #expect(hosted.field.stringValue == "t")
        try await hosted.press(.return)
        #expect(shelf.ran == [listed[0]])
    }

    @Test func lettersAndReturnPressedBeforeThePaletteIsDrawnAgainRunTheBestMatchForAllOfThem() async throws {
        let shelf = Shelf(["Tone", "Toner", "Tonic", "Other"])
        let hosted = try await host(shelf)
        let listed = PaneCommandFilter.results(in: shelf.sections, matching: "ton").flatMap(\.commands).map(\.id)

        // As when the keys were pressed while the palette was busy, and are dealt with one after another.
        try hosted.send("t")
        try hosted.send("o")
        try hosted.send("n")
        try hosted.send(.return)
        try await hosted.settle()
        #expect(shelf.ran == [listed[0]])

        // A row chosen before the last letter is not the one, though it is still listed.
        try await hosted.type("t")
        try await hosted.press(.down)
        try await hosted.press(.down)
        try hosted.send("o")
        try hosted.send(.return)
        try await hosted.settle()
        #expect(shelf.ran == [listed[0], listed[0]])
    }

    // MARK: Prompts

    @Test func inAPromptReturnRunsTheChoiceAnArrowKeyChose() async throws {
        let shelf = Shelf(["One", "Two", "Three"], promptID: "pick")
        let hosted = try await host(shelf)

        try await hosted.press(.down)
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two"])
    }

    @Test(arguments: placements)
    func inAPromptThatSearchesReturnRunsTheRowAnArrowKeyChose(in placement: PaneCommandPalette.Placement) async throws {
        let shelf = Shelf(["Tone", "Two", "Three"], promptID: "find")
        let hosted = try await host(shelf, placement: placement)

        try await hosted.type("t")
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two"])
    }

    @Test func whatASearchFindsWithNoKeyPressedHasItsBestMatchRunByReturn() async throws {
        let shelf = Shelf([], promptID: "find")
        let hosted = try await host(shelf)

        // Nothing is found for what is typed until the search has something to look through.
        try await hosted.type("t")
        shelf.titles = ["Tone", "Two"]
        try await hosted.settle()
        try await hosted.press(.return)
        #expect(shelf.ran == ["Tone"])
    }

    @Test func whatASearchFindsAnewAfterARowWasChosenIsChosenFromAsItIsNow() async throws {
        let shelf = Shelf(["Tone", "Two", "Three"], promptID: "find")
        let hosted = try await host(shelf)

        // The chosen row stays chosen while it is listed, wherever it is listed.
        try await hosted.type("t")
        try await hosted.press(.down)
        shelf.titles = ["Three", "Two", "Tone"]
        try await hosted.settle()
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two"])

        // Once it has gone, the best match is the one.
        try await hosted.type("t")
        try await hosted.press(.down)
        shelf.titles = ["Three", "Tone", "Ten"]
        try await hosted.settle()
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two", "Three"])
    }

    // MARK: In a window of panes

    @Test func inANewPaneReturnRunsTheRowAnArrowKeyChose() async throws {
        let shelf = Shelf(["One", "Two", "Three"])
        let store = PaneStore<String>()
        store.open("a")
        store.split(.right)
        #expect(store.focusedPane?.isEmpty == true)
        let hosted = try await host(store, listing: shelf)

        // Nothing typed, down to the first row, and return once.
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == ["One"])
        #expect(store.tab?.panes.count == 2)

        try await hosted.press(.down)
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == ["One", "Two"])
    }

    @Test func inAPaneThatWasFocusedAfterItWasShownReturnShowsTheChosenCommandsPrompt() async throws {
        let shelf = Shelf(["One", "Two", "Three"])
        let store = PaneStore<String>()
        store.open("a")
        store.split(.right)
        let first = try #require(store.focusedPane?.id)
        store.split(.right)
        #expect(store.tab?.panes.filter(\.isEmpty).count == 2)
        // The first empty pane's palette, which is shown without the keyboard: the second pane has it.
        let hosted = try await host(store, listing: shelf)

        store.focus(first)
        try await hosted.settle()
        for _ in 0..<4 {
            try await hosted.press(.down)
        }
        try await hosted.press(.return)
        #expect(store.palettePromptID == "pick")
        #expect(shelf.ran == [])

        // Inside the prompt, a choice is run.
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == ["One"])
        #expect(store.palettePromptID == nil)
    }

    @Test func inAnEmptyTabReturnRunsTheRowAnArrowKeyChose() async throws {
        let shelf = Shelf(["One", "Two", "Three"])
        let store = PaneStore<String>()
        store.open("a")
        store.newTab()
        #expect(store.tab?.isEmpty == true)
        let hosted = try await host(store, listing: shelf)

        try await hosted.press(.down)
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == ["Two"])
    }

    @Test func overThePanesReturnRunsTheRowAnArrowKeyChoseAndNotTheBestMatch() async throws {
        // Names none of the store's own commands match.
        let shelf = Shelf(["Quince", "Quiche", "Quill"])
        let store = PaneStore<String>()
        store.open("a")
        store.togglePalette()
        #expect(store.isPalettePresented)
        let hosted = try await host(store, listing: shelf)
        let listed = PaneCommandFilter.results(in: shelf.sections, matching: "qui").flatMap(\.commands).map(\.id)
        try #require(listed.count == 3)

        try await hosted.type("qui")
        try await hosted.press(.down)
        try await hosted.press(.return)
        #expect(shelf.ran == [listed[1]])
        #expect(!store.isPalettePresented)
    }

    // MARK: Tab

    @Test func tabCompletesToTheRowAnArrowKeyChose() async throws {
        let shelf = Shelf(["Tone", "Two", "Three"], promptID: "find")
        let hosted = try await host(shelf)

        // The best match, with no row chosen.
        try await hosted.type("t")
        try await hosted.press(.tab)
        #expect(hosted.field.stringValue == "Tone/")
        #expect(hosted.field.currentEditor() != nil, "Tab leaves the keyboard in the field")

        // The text Tab put there is typed text like any other: nothing has a "/" in its title.
        try await hosted.press(.tab)
        #expect(hosted.field.stringValue == "Tone/")
        #expect(shelf.ran == [])
    }

    @Test func tabCompletesToTheRowTheArrowKeysMovedTo() async throws {
        let shelf = Shelf(["Tone", "Two", "Three"], promptID: "find")
        let hosted = try await host(shelf)

        try await hosted.type("t")
        try await hosted.press(.down)
        try await hosted.press(.down)
        try await hosted.press(.tab)
        #expect(hosted.field.stringValue == "Three/")
    }

    @Test func tabPressedBeforeThePaletteIsDrawnAgainCompletesToTheRowJustChosen() async throws {
        let shelf = Shelf(["Tone", "Two", "Three"], promptID: "find")
        let hosted = try await host(shelf)

        try await hosted.type("t")
        try hosted.send(.down)
        try hosted.send(.tab)
        try await hosted.settle()
        #expect(hosted.field.stringValue == "Two/")
    }
}
#endif
