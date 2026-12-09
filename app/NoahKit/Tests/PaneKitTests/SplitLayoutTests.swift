import CoreGraphics
import Foundation
import Testing

@testable import PaneKit

@Suite struct SplitLayoutTests {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    /// `a` on top, with `b` and `c` side by side below it: the three-split mock.
    var threeSplits: SplitLayout {
        var layout = SplitLayout.pane(a)
        layout.insert(b, beside: a, direction: .down)
        layout.insert(c, beside: b, direction: .right)
        return layout
    }

    /// Panes side by side with the given shares of the row.
    func row(_ panes: [UUID], _ fractions: [Double]? = nil) -> SplitLayout {
        .split(SplitLayout.Split(axis: .horizontal, children: panes.map { .pane($0) }, fractions: fractions))
    }

    /// The shares of the split a path of child indexes leads to, rounded to three places.
    func shares(_ layout: SplitLayout?, at path: [Int] = []) -> [Double] {
        guard case .split(let split) = layout else { return [] }
        if let first = path.first {
            return shares(split.children[first], at: Array(path.dropFirst()))
        }
        return split.shares.map { ($0 * 1000).rounded() / 1000 }
    }

    /// Whether every split in a layout has a share for each child, none of them negative, that sum to one.
    func sharesSumToOne(_ layout: SplitLayout?) -> Bool {
        guard case .split(let split) = layout else { return true }
        return split.shares.count == split.children.count
            && split.shares.allSatisfy { $0 >= 0 }
            && abs(split.shares.reduce(0, +) - 1) < 1e-9
            && split.children.allSatisfy(sharesSumToOne)
    }

    @Test func splittingAPaneCreatesAnEvenSplit() throws {
        var layout = SplitLayout.pane(a)
        let result1 = layout.insert(b, beside: a, direction: .right)
        #expect(result1)

        guard case .split(let split) = layout else {
            Issue.record("Expected a split")
            return
        }
        #expect(split.axis == .horizontal)
        #expect(split.children == [.pane(a), .pane(b)])
        #expect(split.shares == [0.5, 0.5])
    }

    @Test func splittingLeftOrUpPutsTheNewPaneFirst() {
        var layout = SplitLayout.pane(a)
        layout.insert(b, beside: a, direction: .left)
        #expect(layout.paneIDs == [b, a])

        layout.insert(c, beside: a, direction: .up)
        #expect(layout.paneIDs == [b, c, a])
    }

    @Test func splittingAlongTheSameAxisJoinsTheExistingSplit() {
        var layout = SplitLayout.pane(a)
        layout.insert(b, beside: a, direction: .right)
        layout.insert(c, beside: a, direction: .right)

        guard case .split(let split) = layout else {
            Issue.record("Expected a split")
            return
        }
        #expect(split.children == [.pane(a), .pane(c), .pane(b)])
        #expect(shares(layout) == [0.333, 0.333, 0.333], "Not half of the pane that was split")
    }

    @Test(arguments: [SplitDirection.right, .left, .down, .up])
    func aPaneThatJoinsARowOrColumnTakesAnEqualShare(direction: SplitDirection) {
        var layout = SplitLayout.pane(a)
        layout.insert(b, beside: a, direction: direction)
        #expect(shares(layout) == [0.5, 0.5])

        layout.insert(c, beside: b, direction: direction)
        #expect(shares(layout) == [0.333, 0.333, 0.333])

        layout.insert(d, beside: a, direction: direction)
        #expect(shares(layout) == [0.25, 0.25, 0.25, 0.25])
        #expect(sharesSumToOne(layout))
    }

    @Test func aRowSizedByHandKeepsItsProportionsWhenAPaneJoins() {
        var layout = row([a, b], [0.7, 0.3])
        layout.insert(c, beside: b, direction: .right)
        #expect(layout.paneIDs == [a, b, c])
        #expect(shares(layout) == [0.467, 0.2, 0.333], "7 to 3 between the first two, beside the new third")
        #expect(sharesSumToOne(layout))

        // Wherever in the row it goes in.
        var other = row([a, b], [0.7, 0.3])
        other.insert(c, beside: a, direction: .left)
        #expect(other.paneIDs == [c, a, b])
        #expect(shares(other) == [0.333, 0.467, 0.2])
    }

    @Test func splittingAcrossTheAxisSharesThePaneHalfAndHalf() {
        var layout = row([a, b], [0.7, 0.3])
        layout.insert(c, beside: b, direction: .down)
        #expect(shares(layout) == [0.7, 0.3], "The row is as it was")
        #expect(shares(layout, at: [1]) == [0.5, 0.5])

        // A third pane in that column takes a third of it, and still nothing of the row.
        layout.insert(d, beside: c, direction: .down)
        #expect(shares(layout) == [0.7, 0.3])
        #expect(shares(layout, at: [1]) == [0.333, 0.333, 0.333])
        #expect(sharesSumToOne(layout))
    }

    @Test func splittingAcrossTheAxisNests() {
        #expect(threeSplits.paneIDs == [a, b, c])
        guard case .split(let outer) = threeSplits, case .split(let inner) = outer.children[1] else {
            Issue.record("Expected a nested split")
            return
        }
        #expect(outer.axis == .vertical)
        #expect(inner.axis == .horizontal)
    }

    @Test func insertingBesideAMissingPaneFails() {
        var layout = SplitLayout.pane(a)
        let result2 = layout.insert(b, beside: c, direction: .right)
        #expect(!result2)
        #expect(layout == .pane(a))
    }

    @Test func removingCollapsesASplitWithOneChild() {
        #expect(threeSplits.removing(c)?.paneIDs == [a, b])
        guard case .split(let split) = threeSplits.removing(c) else {
            Issue.record("Expected a split")
            return
        }
        #expect(split.children == [.pane(a), .pane(b)])
        #expect(SplitLayout.pane(a).removing(a) == nil)
    }

    @Test func removingMergesASplitIntoAParentOnTheSameAxis() {
        // a | (b over (c | d)), then b goes: the inner row joins the outer row.
        var layout = SplitLayout.pane(a)
        layout.insert(b, beside: a, direction: .right)
        layout.insert(c, beside: b, direction: .down)
        layout.insert(d, beside: c, direction: .right)

        guard case .split(let split) = layout.removing(b) else {
            Issue.record("Expected a split")
            return
        }
        #expect(split.axis == .horizontal)
        #expect(split.children == [.pane(a), .pane(c), .pane(d)])
        #expect(split.shares == [0.5, 0.25, 0.25])
    }

    @Test func removingGivesTheShareBackInProportion() {
        #expect(shares(row([a, b, c]).removing(b)) == [0.5, 0.5])
        #expect(shares(row([a, b, c, d]).removing(a)) == [0.333, 0.333, 0.333])

        // Closing the pane that joined puts a row sized by hand back as it was.
        var layout = row([a, b], [0.7, 0.3])
        layout.insert(c, beside: b, direction: .right)
        #expect(shares(layout.removing(c)) == [0.7, 0.3])
        #expect(shares(layout.removing(a)) == [0.375, 0.625], "3 to 5, as 0.2 is to a third")
        #expect(sharesSumToOne(layout.removing(a)))
    }

    @Test func arrangementLeavesGapsAndFillsTheBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 750, height: 908)
        let arrangement = threeSplits.arrangement(in: bounds, spacing: 8)

        #expect(arrangement.frames[a] == CGRect(x: 0, y: 0, width: 750, height: 450))
        #expect(arrangement.frames[b] == CGRect(x: 0, y: 458, width: 371, height: 450))
        #expect(arrangement.frames[c] == CGRect(x: 379, y: 458, width: 371, height: 450))

        #expect(arrangement.dividers.count == 2)
        #expect(arrangement.dividers.map(\.frame).contains(CGRect(x: 0, y: 450, width: 750, height: 8)))
        #expect(arrangement.dividers.map(\.frame).contains(CGRect(x: 371, y: 458, width: 8, height: 450)))
    }

    @Test func resizingMovesOnlyTheTwoNeighborsAndRespectsTheMinimum() {
        var layout = row([a, b, c], [0.5, 0.25, 0.25])
        guard case .split(let split) = layout else { return }

        layout.resize(split: split.id, divider: 0, to: 0.6)
        guard case .split(let resized) = layout else { return }
        #expect(resized.shares[0] == 0.6)
        #expect(abs(resized.shares[1] - 0.15) < 1e-9)
        #expect(resized.shares[2] == 0.25)

        layout.resize(split: split.id, divider: 0, to: 0.99, minimum: 0.1)
        guard case .split(let clamped) = layout else { return }
        #expect(abs(clamped.shares[0] - 0.65) < 1e-9)
        #expect(abs(clamped.shares[1] - 0.1) < 1e-9)
    }

    @Test func resizingFindsNestedSplits() {
        var layout = threeSplits
        guard case .split(let outer) = layout, case .split(let inner) = outer.children[1] else { return }

        let result3 = layout.resize(split: inner.id, divider: 0, to: 0.3)
        #expect(result3)
        let result4 = layout.resize(split: UUID(), divider: 0, to: 0.3)
        #expect(!result4)

        let frames = layout.arrangement(in: CGRect(x: 0, y: 0, width: 1000, height: 1000), spacing: 0).frames
        #expect(frames[b]?.width == 300)
        #expect(frames[c]?.width == 700)
    }

    @Test func neighborsFollowSharedEdges() {
        let layout = threeSplits
        #expect(layout.neighbor(of: a, toward: .down) == b)
        #expect(layout.neighbor(of: b, toward: .right) == c)
        #expect(layout.neighbor(of: c, toward: .left) == b)
        #expect(layout.neighbor(of: b, toward: .up) == a)
        #expect(layout.neighbor(of: c, toward: .up) == a)
        #expect(layout.neighbor(of: a, toward: .up) == nil)
        #expect(layout.neighbor(of: c, toward: .right) == nil)
    }

    @Test func neighborPrefersTheLargestOverlap() {
        var layout = threeSplits
        guard case .split(let outer) = layout, case .split(let inner) = outer.children[1] else { return }
        layout.resize(split: inner.id, divider: 0, to: 0.3)
        #expect(layout.neighbor(of: a, toward: .down) == c)
    }

    @Test func unusableFractionsFallBackToEqualShares() {
        let split = SplitLayout.Split(axis: .horizontal, children: [.pane(a), .pane(b)], fractions: [0, 0])
        #expect(split.shares == [0.5, 0.5])
        let mismatched = SplitLayout.Split(axis: .horizontal, children: [.pane(a), .pane(b)], fractions: [1])
        #expect(mismatched.shares == [0.5, 0.5])
    }

    // MARK: Balancing

    @Test func balancingARowMakesItsPanesTheSameWidth() {
        #expect(shares(row([a, b, c], [0.6, 0.3, 0.1]).balanced()) == [0.333, 0.333, 0.333])
        #expect(shares(row([a, b], [0.9, 0.1]).balanced()) == [0.5, 0.5])
        #expect(SplitLayout.pane(a).balanced() == .pane(a))
    }

    @Test func balancingAPaneBesideAColumnHalvesBoth() {
        // a | (b over c)
        var layout = row([a, b], [0.8, 0.2])
        layout.insert(c, beside: b, direction: .down)
        guard case .split(let outer) = layout, case .split(let inner) = outer.children[1] else {
            Issue.record("Expected a nested split")
            return
        }
        layout.resize(split: inner.id, divider: 0, to: 0.25)
        #expect(shares(layout, at: [1]) == [0.25, 0.75])

        let balanced = layout.balanced()
        #expect(shares(balanced) == [0.5, 0.5], "A column is as wide as one pane")
        #expect(shares(balanced, at: [1]) == [0.5, 0.5])
        #expect(balanced.paneIDs == layout.paneIDs)
    }

    @Test func balancingCountsThePanesANestedRowSpans() {
        // a | ((b | c) over d)
        var layout = row([a, b], [0.5, 0.5])
        layout.insert(d, beside: b, direction: .down)
        layout.insert(c, beside: b, direction: .right)
        guard case .split(let outer) = layout, case .split(let column) = outer.children[1],
              case .split(let inner) = column.children[0] else {
            Issue.record("Expected a row in a column in a row")
            return
        }
        layout.resize(split: inner.id, divider: 0, to: 0.8)
        layout.resize(split: column.id, divider: 0, to: 0.3)

        let balanced = layout.balanced()
        #expect(shares(balanced) == [0.333, 0.667], "The column holds a row of two, so it is two panes wide")
        #expect(shares(balanced, at: [1]) == [0.5, 0.5], "Its row of two is one pane tall, like the pane under it")
        #expect(shares(balanced, at: [1, 0]) == [0.5, 0.5])
        #expect(sharesSumToOne(balanced))

        let frames = balanced.arrangement(in: CGRect(x: 0, y: 0, width: 900, height: 600), spacing: 0).frames
        #expect(frames[a]?.width == 300)
        #expect(frames[b]?.width == 300)
        #expect(frames[c]?.width == 300)
        #expect(frames[d] == CGRect(x: 300, y: 300, width: 600, height: 300), "Under both of them")
    }

    @Test func balancingCountsTheWidestOfTheRowsInAColumn() {
        // (a | b | c) over (d | e): three panes wide, two tall. Beside it, f is one pane wide.
        let e = UUID(), f = UUID()
        let top = row([a, b, c], [0.2, 0.2, 0.6])
        let bottom = row([d, e], [0.9, 0.1])
        let column = SplitLayout.split(SplitLayout.Split(axis: .vertical, children: [top, bottom], fractions: [0.9, 0.1]))
        let layout = SplitLayout.split(SplitLayout.Split(
            axis: .horizontal, children: [column, .pane(f)], fractions: [0.5, 0.5]
        ))

        let balanced = layout.balanced()
        #expect(shares(balanced) == [0.75, 0.25])
        #expect(shares(balanced, at: [0]) == [0.5, 0.5])
        #expect(shares(balanced, at: [0, 0]) == [0.333, 0.333, 0.333])
        #expect(shares(balanced, at: [0, 1]) == [0.5, 0.5])
        #expect(sharesSumToOne(balanced))
    }

    @Test func balancingKeepsTheSplitsAndTheirOrder() {
        var layout = threeSplits
        guard case .split(let outer) = layout, case .split(let inner) = outer.children[1] else { return }
        layout.resize(split: outer.id, divider: 0, to: 0.7)
        layout.resize(split: inner.id, divider: 0, to: 0.2)

        // The three-split mock comes back as it was made: the same splits, by ID, with even shares.
        #expect(layout != threeSplits)
        let balanced = layout.balanced()
        guard case .split(let after) = balanced, case .split(let afterInner) = after.children[1] else {
            Issue.record("Expected a nested split")
            return
        }
        #expect(after.id == outer.id && afterInner.id == inner.id)
        #expect(balanced.paneIDs == [a, b, c])
        #expect(shares(balanced) == [0.5, 0.5])
        #expect(shares(balanced, at: [1]) == [0.5, 0.5])
        #expect(balanced.balanced() == balanced, "Balancing again changes nothing")
    }

    @Test func balancingReplacesFractionsThatCannotBeUsed() {
        // Too few, none at all, negative, and zero throughout.
        for fractions in [[1.0], [], [-1, 2, 3], [0, 0, 0]] as [[Double]] {
            let layout = SplitLayout.split(SplitLayout.Split(
                axis: .vertical, children: [.pane(a), .pane(b), .pane(c)], fractions: fractions
            ))
            let balanced = layout.balanced()
            guard case .split(let split) = balanced else {
                Issue.record("Expected a split")
                continue
            }
            #expect(split.fractions.count == 3, "Stored for every child, not only made up when read")
            #expect(abs(split.fractions.reduce(0, +) - 1) < 1e-9)
            #expect(shares(balanced) == [0.333, 0.333, 0.333])
            #expect(sharesSumToOne(balanced))
        }
    }

    @Test func balancingADividerEvensOnlyItsTwoSides() {
        var layout = row([a, b, c], [0.5, 0.1, 0.4])
        guard case .split(let split) = layout else { return }

        layout = layout.balancing(split: split.id, divider: 0)
        #expect(shares(layout) == [0.3, 0.3, 0.4], "The two share what they had between them")
        layout = layout.balancing(split: split.id, divider: 1)
        #expect(shares(layout) == [0.3, 0.35, 0.35])
        #expect(sharesSumToOne(layout))

        #expect(layout.balancing(split: split.id, divider: 2) == layout, "There is no such divider")
        #expect(layout.balancing(split: UUID(), divider: 0) == layout)
    }

    @Test func balancingADividerFindsNestedSplitsAndCountsThePanesOnEachSide() {
        // a | ((b | c) over d): the divider after `a` has one pane on one side and a row of two on the other.
        var layout = row([a, b], [0.5, 0.5])
        layout.insert(d, beside: b, direction: .down)
        layout.insert(c, beside: b, direction: .right)
        guard case .split(let outer) = layout, case .split(let column) = outer.children[1],
              case .split(let inner) = column.children[0] else { return }
        layout.resize(split: inner.id, divider: 0, to: 0.8)

        let nested = layout.balancing(split: inner.id, divider: 0)
        #expect(shares(nested, at: [1, 0]) == [0.5, 0.5])
        #expect(shares(nested) == [0.5, 0.5], "Nothing else moved")

        let outerBalanced = layout.balancing(split: outer.id, divider: 0)
        #expect(shares(outerBalanced) == [0.333, 0.667])
        #expect(shares(outerBalanced, at: [1, 0]) == [0.8, 0.2], "The splits inside are left alone")
    }

    @Test func sharesSumToOneThroughEveryKindOfEdit() {
        let e = UUID()
        var layout = row([a, b], [0.7, 0.3])
        var seen: [SplitLayout?] = [layout]
        layout.insert(c, beside: a, direction: .right)
        seen.append(layout)
        layout.insert(d, beside: c, direction: .down)
        seen.append(layout)
        layout.insert(e, beside: d, direction: .left)
        seen.append(layout)
        if case .split(let split) = layout {
            layout.resize(split: split.id, divider: 1, to: 0.45)
            seen.append(layout)
            seen.append(layout.balancing(split: split.id, divider: 0))
        }
        seen.append(layout.balanced())
        seen.append(layout.moving(a, beside: e, direction: .up))
        seen.append(layout.moving(e, toward: .right))
        seen.append(layout.removing(c))
        seen.append(layout.removing(d)?.removing(e))
        seen.append(layout.removing(d)?.removing(e)?.balanced())

        for layout in seen {
            #expect(layout != nil)
            #expect(sharesSumToOne(layout))
        }
    }

    @Test func layoutSurvivesCoding() throws {
        let layout = threeSplits
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(SplitLayout.self, from: data) == layout)
    }
}

#if os(macOS)
import AppKit
import SwiftUI

@MainActor
@Suite struct PaneDividerViewTests {

    @Test func aDividerIsDraggedToResizeAndDoubleClickedToBalance() throws {
        _ = NSApplication.shared
        let store = PaneStore<String>()
        store.open("a")
        store.open("b", in: .split(.right))

        let view = PanesView(store) { PaneDescription($0) } content: { context in
            Text(context.route).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        let window = PaneFloatViewTests.OffscreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = PaneFloatViewTests.FirstMouseHost(rootView: view)
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        func settle(_ seconds: TimeInterval = 0.02) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            window.contentView?.superview?.layoutSubtreeIfNeeded()
        }
        settle(0.5)

        let height = try #require(window.contentView?.superview?.bounds.height)
        // Where the tab's area is in the window: centered, above the window's bottom margin.
        let area = CGPoint(x: (1200 - store.paneAreaSize.width) / 2, y: height - store.paneAreaSize.height - 8)
        func send(_ type: NSEvent.EventType, _ point: CGPoint, clickCount: Int = 1) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: area.x + point.x, y: height - (area.y + point.y)), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: clickCount, pressure: 1
            ))
            NSApp.sendEvent(event)
            settle()
        }
        /// The middle of the divider, where it is now.
        func divider() throws -> CGPoint {
            let bounds = CGRect(origin: .zero, size: store.paneAreaSize)
            let divider = try #require(store.tab?.arrangement(in: bounds, spacing: PaneMetrics.gutter).dividers.first)
            return CGPoint(x: divider.frame.midX, y: divider.frame.midY)
        }
        func leadingShare() -> Double {
            guard case .split(let split) = store.tab?.layout else { return 0 }
            return split.shares[0]
        }
        func drag(by distance: CGFloat) throws {
            let start = try divider()
            try send(.leftMouseDown, start)
            for step in 1...10 {
                try send(.leftMouseDragged, CGPoint(x: start.x + distance * CGFloat(step) / 10, y: start.y))
            }
            try send(.leftMouseUp, CGPoint(x: start.x + distance, y: start.y))
            settle(0.3)
        }
        func click(_ point: CGPoint, count: Int) throws {
            for click in 1...count {
                try send(.leftMouseDown, point, clickCount: click)
                try send(.leftMouseUp, point, clickCount: click)
            }
            settle(0.5)
        }
        // The length the two panes share, which is what a drag's distance is a part of.
        let extent = store.paneAreaSize.width - PaneMetrics.gutter

        try drag(by: 100)
        #expect(abs(leadingShare() - (0.5 + 100 / extent)) < 0.001, "The divider goes as far as the pointer")

        // One click moves nothing, and two balance the sides.
        try click(try divider(), count: 1)
        #expect(abs(leadingShare() - (0.5 + 100 / extent)) < 0.001)
        try click(try divider(), count: 2)
        #expect(leadingShare() == 0.5)

        // The divider is dragged afterwards as it was before.
        try drag(by: -150)
        #expect(abs(leadingShare() - (0.5 - 150 / extent)) < 0.001)
    }
}
#endif
