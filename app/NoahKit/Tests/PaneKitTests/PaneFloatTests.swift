import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import PaneKit

@MainActor
@Suite struct PaneFloatTests {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

    /// A store with panes "a", "b" and "c" side by side, and "c" focused.
    func threePanes() -> PaneStore<String> {
        let store = PaneStore<String>()
        store.paneAreaSize = bounds.size
        store.open("a")
        store.open("b", in: .split(.right))
        store.open("c", in: .split(.right))
        return store
    }

    func id(_ route: String, in store: PaneStore<String>) throws -> UUID {
        try #require(store.tab?.panes.first { $0.route == route }?.id)
    }

    func routes(_ ids: [UUID], in store: PaneStore<String>) -> [String] {
        ids.compactMap { store.tab?.pane($0)?.route }
    }

    // MARK: Floating and docking

    @Test func floatingLiftsAPaneOutOfTheSplitAndKeepsItsFocus() throws {
        let store = threePanes()
        store.toggleFloating()
        let tab = try #require(store.tab)

        #expect(routes(tab.tiledPaneIDs, in: store) == ["a", "b"])
        #expect(routes(tab.floats.map(\.id), in: store) == ["c"])
        #expect(tab.focusedPane?.route == "c")
        #expect(tab.panes.count == 3)

        // It starts toward the bottom trailing corner, inside the tab's area.
        let frame = try #require(tab.floatFrames(in: bounds).first?.frame)
        #expect(frame.size == PaneFloat.defaultSize)
        #expect(frame.maxX == bounds.maxX - 32)
        #expect(frame.maxY == bounds.maxY - 32)
    }

    @Test func theLastPaneOfTheSplitStaysThere() throws {
        let store = PaneStore<String>()
        store.open("a")
        #expect(store.command(.floatPane)?.isEnabled == false)
        store.toggleFloating()
        #expect(store.tab?.floats.isEmpty == true)

        // With one floating, the other is the split's last and can't follow it.
        store.open("b", in: .split(.right))
        store.toggleFloating()
        store.toggleFloating(try id("a", in: store))
        #expect(routes(store.tab?.tiledPaneIDs ?? [], in: store) == ["a"])
        #expect(routes(store.tab?.floats.map(\.id) ?? [], in: store) == ["b"])
    }

    @Test func aSecondFloatingPaneStartsOffsetFromTheFirst() throws {
        let store = threePanes()
        store.toggleFloating()
        store.toggleFloating(try id("b", in: store))
        let frames = try #require(store.tab).floatFrames(in: bounds)

        #expect(routes(frames.map(\.id), in: store) == ["c", "b"])
        #expect(frames[1].frame.origin == CGPoint(x: frames[0].frame.minX - 24, y: frames[0].frame.minY - 24))
    }

    @Test func dockingPutsThePaneRightOfTheSplitPaneThatLastHadFocus() throws {
        let store = threePanes()
        store.focus(try id("a", in: store))
        store.toggleFloating(try id("c", in: store))
        #expect(store.focusedPane?.route == "c")
        #expect(store.command(.floatPane)?.title == "Dock Pane")

        store.toggleFloating()
        let tab = try #require(store.tab)
        #expect(routes(tab.tiledPaneIDs, in: store) == ["a", "c", "b"])
        guard case .split(let split) = tab.layout else {
            Issue.record("Expected a split")
            return
        }
        #expect(split.shares.allSatisfy { abs($0 - 1.0 / 3) < 1e-9 }, "It joins the row with an equal share")
        #expect(tab.floats.isEmpty)
        #expect(tab.focusedPane?.route == "c")
        #expect(store.command(.floatPane)?.title == "Float Pane")
    }

    @Test func focusingAFloatingPaneBringsItToTheFront() throws {
        let store = threePanes()
        let b = try id("b", in: store), c = try id("c", in: store)
        store.open("d", in: .split(.right))
        store.toggleFloating(b)
        store.toggleFloating(c)
        #expect(store.tab?.floats.map(\.id) == [b, c])

        store.focus(b)
        #expect(store.tab?.floats.map(\.id) == [c, b])
    }

    // MARK: Moving and resizing

    @Test func aFloatingPaneStaysInsideTheTabsArea() throws {
        let store = threePanes()
        let c = try id("c", in: store)
        store.toggleFloating()

        store.setFloatFrame(CGRect(x: 900, y: -50, width: 300, height: 200), of: c)
        #expect(store.tab?.float(c)?.frame == CGRect(x: 700, y: 0, width: 300, height: 200))

        // A smaller area moves it in, and shrinks it only when it can't fit. What was saved isn't changed.
        let small = CGRect(x: 0, y: 0, width: 260, height: 500)
        #expect(store.tab?.float(c)?.frame(in: small) == CGRect(x: 0, y: 0, width: 260, height: 200))
        #expect(store.tab?.float(c)?.frame.minX == 700)
    }

    @Test func aFloatingPaneIsNoSmallerThanTheMinimum() {
        let fitted = PaneFloat.fit(CGRect(x: 10, y: 10, width: 50, height: 20), in: bounds)
        #expect(fitted.size == PaneFloat.minimumSize)
    }

    @Test func draggingAnEdgeMovesOnlyThatEdge() {
        let frame = CGRect(x: 100, y: 100, width: 400, height: 300)
        #expect(PaneFloatHandle.trailing.resizing(frame, by: CGSize(width: 50, height: 90), in: bounds)
            == CGRect(x: 100, y: 100, width: 450, height: 300))
        #expect(PaneFloatHandle.topLeading.resizing(frame, by: CGSize(width: -20, height: 30), in: bounds)
            == CGRect(x: 80, y: 130, width: 420, height: 270))
        // An edge stops at the edge of the area, and where the pane would get too small.
        #expect(PaneFloatHandle.bottom.resizing(frame, by: CGSize(width: 0, height: 900), in: bounds).maxY == bounds.maxY)
        #expect(PaneFloatHandle.leading.resizing(frame, by: CGSize(width: 900, height: 0), in: bounds)
            == CGRect(x: 500 - PaneFloat.minimumSize.width, y: 100, width: PaneFloat.minimumSize.width, height: 300))
    }

    // MARK: Minimizing

    @Test func onlyAFloatingPaneCanBeMinimized() throws {
        let store = threePanes()
        #expect(store.command(.minimizePane)?.isEnabled == false)
        store.minimize()
        #expect(store.tab?.minimizedPanes.isEmpty == true)

        store.toggleFloating()
        #expect(store.command(.minimizePane)?.isEnabled == true)
    }

    @Test func minimizingPutsThePaneAwayAndGivesFocusBackToTheSplit() throws {
        let store = threePanes()
        let c = try id("c", in: store)
        store.focus(try id("a", in: store))
        store.toggleFloating(c)
        let frame = try #require(store.tab?.float(c)?.frame)

        store.minimize()
        var tab = try #require(store.tab)
        #expect(tab.minimizedPanes.map(\.route) == ["c"])
        #expect(tab.floatFrames(in: bounds).isEmpty)
        #expect(tab.focusedPane?.route == "a")
        #expect(tab.panes.count == 3, "The pane is kept, with its history")

        store.restore(c)
        tab = try #require(store.tab)
        #expect(tab.minimizedPanes.isEmpty)
        #expect(tab.focusedPane?.route == "c")
        #expect(tab.float(c)?.frame == frame)
    }

    @Test func chipsAreInTheOrderTheirPanesWereMinimized() throws {
        let store = threePanes()
        let b = try id("b", in: store), c = try id("c", in: store)
        store.open("d", in: .split(.right))
        store.toggleFloating(b)
        store.toggleFloating(c)

        store.minimize(c)
        store.minimize(b)
        #expect(store.tab?.minimizedPanes.map(\.route) == ["c", "b"])
    }

    @Test func thePaletteOffersToShowEachMinimizedPane() throws {
        let store = threePanes()
        store.toggleFloating()
        store.minimize()
        let sections = store.paletteSections(commands: [], workspaceLabel: { PaneLabel($0) }) { PaneDescription($0) }
        let section = try #require(sections.first { $0.title == "Minimized" })
        #expect(section.commands.map(\.title) == ["Show c"])

        section.commands[0].action()
        #expect(store.tab?.minimizedPanes.isEmpty == true)
        #expect(store.focusedPane?.route == "c")
    }

    // MARK: Closing

    @Test func closingAFloatingPaneGivesFocusBackToTheSplit() throws {
        let store = threePanes()
        store.focus(try id("b", in: store))
        store.toggleFloating(try id("c", in: store))
        store.closePane()

        let tab = try #require(store.tab)
        #expect(tab.panes.map(\.route) == ["a", "b"])
        #expect(tab.floats.isEmpty)
        #expect(tab.focusedPane?.route == "b")
    }

    @Test func closingTheSplitsLastPanePutsAFloatingOneInItsPlace() throws {
        let store = PaneStore<String>()
        store.open("a")
        store.open("b", in: .split(.right))
        store.toggleFloating()
        store.closePane(try id("a", in: store))

        let tab = try #require(store.tab)
        #expect(routes(tab.tiledPaneIDs, in: store) == ["b"])
        #expect(tab.floats.isEmpty)
        #expect(tab.focusedPane?.route == "b")
    }

    // MARK: Splitting

    @Test func aFloatingPaneIsNotSplit() throws {
        let store = threePanes()
        store.toggleFloating()
        #expect(store.command(.splitRight)?.isEnabled == false)
        store.split(.right)
        #expect(store.tab?.panes.count == 3)

        // Something it opens beside itself goes into the split instead.
        store.open("d", in: .split(.down), from: try id("c", in: store))
        let tab = try #require(store.tab)
        #expect(routes(tab.tiledPaneIDs, in: store) == ["a", "b", "d"])
        #expect(routes(tab.floats.map(\.id), in: store) == ["c"])
    }

    // MARK: Expanding

    @Test func anExpandedFloatingPaneFillsTheTabAndGoesBackToWhereItFloated() throws {
        let store = threePanes()
        let c = try id("c", in: store)
        store.toggleFloating()
        let frame = try #require(store.tab?.floatFrames(in: bounds).first?.frame)

        store.toggleExpanded()
        var tab = try #require(store.tab)
        #expect(tab.arrangement(in: bounds, spacing: 8).frames == [c: bounds])
        #expect(tab.floatFrames(in: bounds).isEmpty)

        store.toggleExpanded()
        tab = try #require(store.tab)
        #expect(tab.floatFrames(in: bounds).first?.frame == frame)
        #expect(tab.arrangement(in: bounds, spacing: 8).frames.count == 2)
    }

    @Test func aFloatingPaneStaysOverAnExpandedPaneOfTheSplit() throws {
        let store = threePanes()
        let a = try id("a", in: store), c = try id("c", in: store)
        store.toggleFloating()
        store.toggleExpanded(a)
        #expect(store.tab?.floatFrames(in: bounds).map(\.id) == [c])

        // Going to the floating pane leaves the pane beneath expanded.
        store.focus(c)
        #expect(store.tab?.expandedPaneID == a)
    }

    // MARK: Focus

    @Test func focusMovesOnAndOffAFloatingPaneByWhereItIs() throws {
        let store = threePanes()
        let a = try id("a", in: store), b = try id("b", in: store), c = try id("c", in: store)
        store.toggleFloating()
        // "a" fills the left half of the area and "b" the right. The floating pane lies over the right of "b".
        store.setFloatFrame(CGRect(x: 700, y: 300, width: 300, height: 300), of: c)

        store.focus(a)
        store.focusNeighbor(.right)
        #expect(store.focusedPane?.id == b)
        store.focusNeighbor(.right)
        #expect(store.focusedPane?.id == c)
        #expect(store.command(.focusRight)?.isEnabled == false)
        store.focusNeighbor(.left)
        #expect(store.focusedPane?.id == b)
    }

    @Test func focusStepsThroughThePanesAndGoesAround() throws {
        let store = threePanes()
        let a = try id("a", in: store), b = try id("b", in: store), c = try id("c", in: store)
        store.toggleFloating()
        store.open("d", in: .split(.down), from: c)
        let d = try id("d", in: store)
        store.toggleFloating(d)

        // The split's panes come first, then the floating ones in the order they were opened. Coming to the
        // front, as a floating pane does when it has the focus, doesn't change its place.
        store.focus(a)
        var visited: [UUID] = []
        for _ in 0..<5 {
            store.focusNextPane()
            visited.append(try #require(store.focusedPane?.id))
        }
        #expect(visited == [b, c, d, a, b])
        visited = []
        for _ in 0..<5 {
            store.focusPreviousPane()
            visited.append(try #require(store.focusedPane?.id))
        }
        #expect(visited == [a, d, c, b, a])

        // A pane that is put away is passed over, and stays put away.
        store.minimize(c)
        store.focus(b)
        store.focusNextPane()
        #expect(store.focusedPane?.id == d)
        store.focusNextPane()
        #expect(store.focusedPane?.id == a)
        #expect(store.tab?.float(c)?.isMinimized == true)

        // The brackets step through panes, and with Option go through a pane's history.
        #expect(store.command(.nextPane)?.shortcut == KeyboardShortcut("]", modifiers: .command))
        #expect(store.command(.previousPane)?.shortcut == KeyboardShortcut("[", modifiers: .command))
        #expect(store.command(.back)?.shortcut == KeyboardShortcut("[", modifiers: [.command, .option]))
        #expect(store.command(.forward)?.shortcut == KeyboardShortcut("]", modifiers: [.command, .option]))

        // A pane on its own has nowhere to step to.
        let alone = PaneStore<String>()
        alone.open("a")
        #expect(alone.command(.nextPane)?.isEnabled == false && alone.command(.previousPane)?.isEnabled == false)
    }

    // MARK: Saving

    @Test func floatingPanesAreSavedWithTheTab() throws {
        let store = threePanes()
        store.toggleFloating()
        store.minimize()
        let tab = try #require(store.tab)
        let decoded = try JSONDecoder().decode(PaneTab<String>.self, from: JSONEncoder().encode(tab))
        #expect(decoded == tab)
    }

    @Test func aTabSavedBeforePanesCouldFloatStillOpens() throws {
        let store = threePanes()
        let tab = try #require(store.tab)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(tab)) as? [String: Any])
        object["floats"] = nil
        object["anchorPaneID"] = nil
        let decoded = try JSONDecoder().decode(PaneTab<String>.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.floats.isEmpty)
        #expect(decoded.panes == tab.panes)
        #expect(decoded.layout == tab.layout)
    }

    // MARK: The title bar

    @Test func aFloatingPanesBarMinimizesInPlaceOfSplitting() {
        let floating = PaneTitleBarContent(parts: PaneTitleBarParts(), density: .regular, allowsSplits: true, isFloating: true)
        #expect(floating.buttons == [.float, .minimize, .expand, .close])
        let tiled = PaneTitleBarContent(parts: PaneTitleBarParts(), density: .regular, allowsSplits: true)
        #expect(tiled.buttons == [.splitRight, .splitDown, .float, .expand, .close])
    }

    // MARK: Chips

    @Test func chipsNarrowTogetherBeforeTheRowScrolls() {
        // With room, each chip is as wide as its title, up to the limit.
        #expect(PaneChipRow.widths(ideal: [90, 120, 400], in: 600, spacing: 8) == [90, 120, 200])
        // Short of room, the widest give way first.
        #expect(PaneChipRow.widths(ideal: [90, 150, 200], in: 356, spacing: 8) == [90, 125, 125])
        // None goes below the least, so the row ends up wider than its room.
        #expect(PaneChipRow.widths(ideal: [90, 150, 200], in: 100, spacing: 8) == [72, 72, 72])
    }

    // MARK: Dragging

    @Test func aDragKeepsItsOwnFrameUntilItEnds() {
        let drag = PaneFloatDrag()
        let a = UUID(), b = UUID()
        let start = CGRect(x: 100, y: 100, width: 300, height: 200)
        #expect(drag.frame(of: a) == nil)
        #expect(drag.end(a) == nil)

        #expect(drag.begin(a, at: start) == start)
        drag.move(to: start.offsetBy(dx: 40, dy: 10))
        #expect(drag.frame(of: a) == start.offsetBy(dx: 40, dy: 10))
        #expect(drag.frame(of: b) == nil, "Only the pane being dragged is anywhere but where it rests")
        // Later steps of the same drag still measure from where the pane began.
        #expect(drag.begin(a, at: start.offsetBy(dx: 40, dy: 10)) == start)

        #expect(drag.end(b) == nil)
        #expect(drag.end(a) == start.offsetBy(dx: 40, dy: 10))
        #expect(drag.frame(of: a) == nil)
    }

    @Test func aDragFollowsThePointerOnlyWhereItsEventsArePassedOn() {
        let drag = PaneFloatDrag()
        let a = UUID()
        let start = CGRect(x: 100, y: 100, width: 300, height: 200)
        let place = { (pointer: CGPoint) in start.offsetBy(dx: pointer.x - 150, dy: pointer.y - 110) }

        _ = drag.begin(a, at: start)
        drag.followPointer(place)
        #expect(!drag.isFollowingPointer, "Nothing is passing the pointer's events on, so the gesture moves the pane")
        #expect(!drag.pointerMoved(to: CGPoint(x: 170, y: 110)))
        #expect(drag.frame(of: a) == start)

        drag.hasPointer = true
        drag.followPointer(place)
        #expect(drag.isFollowingPointer)
        #expect(drag.pointerMoved(to: CGPoint(x: 170, y: 130)))
        #expect(drag.frame(of: a) == start.offsetBy(dx: 20, dy: 20))
        #expect(!drag.pointerMoved(to: CGPoint(x: 170, y: 130)), "The pane is already there")

        // The button comes up before the gesture hears that the drag is over.
        drag.stopFollowingPointer()
        #expect(!drag.pointerMoved(to: CGPoint(x: 400, y: 400)))
        #expect(drag.end(a) == start.offsetBy(dx: 20, dy: 20))

        // A drag that begins afresh doesn't pick up where the last one was following.
        drag.followPointer(place)
        #expect(!drag.isFollowingPointer)
        _ = drag.begin(a, at: start)
        #expect(!drag.isFollowingPointer)
    }
}

#if os(macOS)
import AppKit
import SwiftUI

@MainActor
@Suite struct PaneFloatViewTests {

    /// Counts how often each pane's content has appeared, which it does again when it is built anew.
    @MainActor
    final class Appearances {
        var counts: [String: Int] = [:]
    }

    @Test func aPaneKeepsItsContentWhenItFloatsIsMinimizedAndDocks() throws {
        _ = NSApplication.shared
        let store = PaneStore<String>()
        store.open("a")
        store.open("b", in: .split(.right))
        let b = try #require(store.focusedPane?.id)
        let appearances = Appearances()

        let view = PanesView(store) { PaneDescription($0) } content: { context in
            Text(context.route)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear { appearances.counts[context.route, default: 0] += 1 }
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        func settle() {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        settle()
        #expect(appearances.counts == ["a": 1, "b": 1])

        store.toggleFloating(b)
        settle()
        store.minimize(b)
        settle()
        store.restore(b)
        settle()
        store.toggleFloating(b)
        settle()
        #expect(store.tab?.isFloating(b) == false)
        #expect(appearances.counts == ["a": 1, "b": 1], "A pane built again would lose its place and its state")
    }

    /// A window that stays where it is put, off the screen.
    final class OffscreenWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// Takes a press while its window is in the background, as the test's window is.
    final class FirstMouseHost<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    @Test func draggingTheTitleBarLeavesAFloatingPaneWhereThePointerLetGo() throws {
        _ = NSApplication.shared
        let store = PaneStore<String>()
        store.open("a")
        store.open("b", in: .split(.right))
        let b = try #require(store.focusedPane?.id)

        let view = PanesView(store) { PaneDescription($0) } content: { context in
            Text(context.route).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        let window = OffscreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = FirstMouseHost(rootView: view)
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        func settle(_ seconds: TimeInterval = 0.02) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            window.contentView?.superview?.layoutSubtreeIfNeeded()
        }
        settle(0.5)
        store.toggleFloating(b)
        settle(0.5)

        let resting = try #require(store.tab?.floats.first?.frame)
        let height = try #require(window.contentView?.superview?.bounds.height)
        // Where the tab's area is in the window: centered, above the window's bottom margin.
        let area = CGPoint(x: (1200 - store.paneAreaSize.width) / 2, y: height - store.paneAreaSize.height - 8)
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: area.x + point.x, y: height - (area.y + point.y)), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ))
            NSApp.sendEvent(event)
            settle()
        }

        // An empty part of the title bar, past the pane's name and before its buttons.
        let press = CGPoint(x: resting.minX + resting.width * 0.6, y: resting.minY + 18)
        try send(.leftMouseDown, press)
        for step in 1...20 {
            try send(.leftMouseDragged, CGPoint(x: press.x - CGFloat(step) * 3, y: press.y - CGFloat(step) * 2))
        }
        // The last step is where the button comes up, which only the pointer's own events tell of in time.
        try send(.leftMouseUp, CGPoint(x: press.x - 66, y: press.y - 44))
        settle(0.3)
        #expect(store.tab?.floats.first?.frame == resting.offsetBy(dx: -66, dy: -44))

        // A drag somewhere else afterwards isn't taken for more of the same.
        let elsewhere = CGPoint(x: 150, y: 300)
        try send(.leftMouseDown, elsewhere)
        for step in 1...10 {
            try send(.leftMouseDragged, CGPoint(x: elsewhere.x + CGFloat(step) * 5, y: elsewhere.y + CGFloat(step) * 3))
        }
        try send(.leftMouseUp, CGPoint(x: elsewhere.x + 50, y: elsewhere.y + 30))
        settle(0.3)
        #expect(store.tab?.floats.first?.frame == resting.offsetBy(dx: -66, dy: -44))
    }
}
#endif
