import CoreGraphics
import Foundation
import Testing

@testable import PaneKit

@Suite struct PaneMoveTests {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    /// `a` on top, with `b` and `c` side by side below it: the three-split mock.
    var threeSplits: SplitLayout {
        var layout = SplitLayout.pane(a)
        layout.insert(b, beside: a, direction: .down)
        layout.insert(c, beside: b, direction: .right)
        return layout
    }

    /// `a`, `b` and `c` side by side.
    var row: SplitLayout {
        var layout = SplitLayout.pane(a)
        layout.insert(b, beside: a, direction: .right)
        layout.insert(c, beside: b, direction: .right)
        return layout
    }

    /// The layout written out, such as `v[a h[b c]]`: `h` for side by side, `v` for stacked.
    func text(_ layout: SplitLayout?) -> String {
        guard let layout else { return "nil" }
        switch layout {
        case .pane(let id):
            return [a: "a", b: "b", c: "c", d: "d"][id] ?? "?"
        case .split(let split):
            let children = split.children.map { text($0) }.joined(separator: " ")
            return (split.axis == .horizontal ? "h" : "v") + "[" + children + "]"
        }
    }

    func shares(_ layout: SplitLayout?) -> [Double] {
        guard case .split(let split) = layout else { return [] }
        return split.shares.map { ($0 * 1000).rounded() / 1000 }
    }

    // MARK: Moving beside another pane

    @Test func droppingBesideAPaneSplitsIt() {
        #expect(text(threeSplits) == "v[a h[b c]]")
        #expect(text(threeSplits.moving(a, beside: c, direction: .right)) == "h[b c a]")
        #expect(text(threeSplits.moving(a, beside: c, direction: .down)) == "h[b v[c a]]")
        #expect(text(threeSplits.moving(c, beside: a, direction: .left)) == "v[h[c a] b]")
        #expect(text(threeSplits.moving(b, beside: a, direction: .up)) == "v[b a c]")
    }

    @Test func theMovedPaneTakesAnEqualShareOfTheRowItJoins() {
        let moved = row.moving(a, beside: c, direction: .right)
        #expect(text(moved) == "h[b c a]")
        #expect(shares(moved) == [0.333, 0.333, 0.333])

        // Dropped on one side of a pane across the row's axis, it takes half of that pane.
        let stacked = row.moving(a, beside: c, direction: .down)
        #expect(text(stacked) == "h[b v[c a]]")
        #expect(shares(stacked) == [0.5, 0.5])
    }

    @Test func aDropThatChangesNothingIsRefused() {
        #expect(row.moving(a, beside: b, direction: .left) == nil)
        #expect(row.moving(b, beside: a, direction: .right) == nil)
        #expect(row.moving(a, beside: a, direction: .right) == nil)
        #expect(row.moving(d, beside: a, direction: .right) == nil)
        #expect(row.moving(a, beside: d, direction: .right) == nil)
        #expect(SplitLayout.pane(a).moving(a, beside: b, direction: .right) == nil)
    }

    // MARK: Moving a step

    @Test func neighborsInARowSwap() {
        var layout = row
        guard case .split(let split) = layout else {
            Issue.record("Expected a split")
            return
        }
        layout.resize(split: split.id, divider: 0, to: 0.5)
        #expect(shares(layout) == [0.5, 0.167, 0.333])

        let moved = layout.moving(a, toward: .right)
        #expect(text(moved) == "h[b a c]")
        #expect(shares(moved) == [0.167, 0.5, 0.333], "A pane keeps its size when it swaps")
        #expect(text(moved?.moving(a, toward: .right)) == "h[b c a]")
        #expect(text(layout.moving(c, toward: .left)) == "h[a c b]")
    }

    @Test func aPaneAtTheEdgeHasNowhereToGo() {
        #expect(row.moving(a, toward: .left) == nil)
        #expect(row.moving(c, toward: .right) == nil)
        #expect(threeSplits.moving(a, toward: .up) == nil)
        #expect(SplitLayout.pane(a).moving(a, toward: .left) == nil)
        #expect(row.moving(d, toward: .left) == nil)
    }

    @Test func movingAcrossARowSpansTheWholeLayout() {
        #expect(text(row.moving(b, toward: .up)) == "v[b h[a c]]")
        #expect(text(row.moving(b, toward: .down)) == "v[h[a c] b]")
        #expect(shares(row.moving(b, toward: .up)) == [0.5, 0.5])

        var pair = SplitLayout.pane(a)
        pair.insert(b, beside: a, direction: .right)
        #expect(text(pair.moving(a, toward: .down)) == "v[b a]")
    }

    @Test func aPaneLeavesItsRowOneStepAtATime() {
        let first = threeSplits.moving(b, toward: .up)
        #expect(text(first) == "v[a b c]")
        #expect(shares(first) == [0.333, 0.333, 0.333])

        let second = first?.moving(b, toward: .up)
        #expect(text(second) == "v[b a c]")
        #expect(second?.moving(b, toward: .up) == nil)
    }

    @Test func aPaneJoinsTheGroupNextToIt() {
        let joined = threeSplits.moving(a, toward: .down)
        #expect(text(joined) == "h[a b c]")
        #expect(shares(joined) == [0.333, 0.333, 0.333])

        // And leaves it again on the far side.
        #expect(text(joined?.moving(a, toward: .down)) == "v[h[b c] a]")
    }

    @Test func aPaneInANestedColumnMovesOutToTheNearestMatchingSplit() {
        // v[a h[v[b d] c]]: `b` over `d` in the bottom left.
        var layout = threeSplits
        layout.insert(d, beside: b, direction: .down)
        #expect(text(layout) == "v[a h[v[b d] c]]")

        #expect(text(layout.moving(d, toward: .right)) == "v[a h[b d c]]")
        #expect(text(layout.moving(d, toward: .left)) == "v[a h[d b c]]")
        #expect(text(layout.moving(b, toward: .up)) == "v[a b h[d c]]")
        #expect(text(layout.moving(d, toward: .down)) == "v[a h[b c] d]")
        #expect(text(layout.moving(b, toward: .down)) == "v[a h[v[d b] c]]")
    }

    @Test func everyMoveKeepsEveryPaneAndFillsTheArea() {
        var layout = threeSplits
        layout.insert(d, beside: b, direction: .down)

        func check(_ layout: SplitLayout) {
            #expect(Set(layout.paneIDs) == [a, b, c, d])
            #expect(layout.paneIDs.count == 4)
            let frames = layout.arrangement(in: CGRect(x: 0, y: 0, width: 800, height: 600), spacing: 0).frames
            let area = frames.values.reduce(0) { $0 + $1.width * $1.height }
            let whole: CGFloat = 480_000
            #expect(area == whole, "Panes should tile the whole area: \(text(layout))")
        }
        for id in [a, b, c, d] {
            for direction in SplitDirection.allCases {
                if let moved = layout.moving(id, toward: direction) { check(moved) }
                for target in [a, b, c, d] {
                    if let moved = layout.moving(id, beside: target, direction: direction) { check(moved) }
                }
            }
        }
    }

    // MARK: Drop targets

    @Test func theDropTargetIsTheNearestSideOfThePaneUnderThePoint() {
        let bounds = CGRect(x: 0, y: 0, width: 808, height: 608)
        let arrangement = threeSplits.arrangement(in: bounds, spacing: 8)
        // a: 0,0 808x300. b: 0,308 400x300. c: 408,308 400x300.
        #expect(arrangement.frames[b] == CGRect(x: 0, y: 308, width: 400, height: 300))

        #expect(arrangement.dropTarget(at: CGPoint(x: 20, y: 150)) == .init(paneID: a, direction: .left))
        #expect(arrangement.dropTarget(at: CGPoint(x: 400, y: 20)) == .init(paneID: a, direction: .up))
        #expect(arrangement.dropTarget(at: CGPoint(x: 400, y: 280)) == .init(paneID: a, direction: .down))
        #expect(arrangement.dropTarget(at: CGPoint(x: 380, y: 458)) == .init(paneID: b, direction: .right))
        #expect(arrangement.dropTarget(at: CGPoint(x: 600, y: 330)) == .init(paneID: c, direction: .up))

        // In the gap between the bottom panes: nothing, unless gaps count.
        #expect(arrangement.dropTarget(at: CGPoint(x: 403, y: 458)) == nil)
        #expect(arrangement.dropTarget(at: CGPoint(x: 403, y: 458), spacing: 8) == .init(paneID: b, direction: .right))
        #expect(arrangement.dropTarget(at: CGPoint(x: 900, y: 458), spacing: 8) == nil)
    }

    @Test func theDropFrameIsHalfOfTheTarget() {
        let arrangement = threeSplits.arrangement(in: CGRect(x: 0, y: 0, width: 808, height: 608), spacing: 8)
        #expect(arrangement.frame(of: .init(paneID: b, direction: .right), spacing: 8) == CGRect(x: 204, y: 308, width: 196, height: 300))
        #expect(arrangement.frame(of: .init(paneID: a, direction: .up), spacing: 8) == CGRect(x: 0, y: 0, width: 808, height: 146))
        #expect(arrangement.frame(of: .init(paneID: d, direction: .up), spacing: 8) == nil)
    }

    // MARK: Store

    @MainActor
    @Test func theStoreMovesTheFocusedPaneAndKeepsItFocused() throws {
        let store = PaneStore<String>()
        store.open("a")
        store.open("b", in: .split(.right))
        store.open("c", in: .split(.right))
        let ids = try #require(store.tab?.layout?.paneIDs)
        #expect(store.focusedPane?.route == "c")

        store.movePane(toward: .left)
        #expect(store.tab?.layout?.paneIDs == [ids[0], ids[2], ids[1]])
        #expect(store.focusedPane?.route == "c")

        store.movePane(ids[0], beside: ids[1], direction: .right)
        #expect(store.tab?.layout?.paneIDs == [ids[2], ids[1], ids[0]])
        #expect(store.focusedPane?.route == "a", "A dropped pane takes focus")

        #expect(store.command(.movePaneRight)?.isEnabled == false)
        #expect(store.command(.movePaneLeft)?.isEnabled == true)
        #expect(store.command(.movePaneUp)?.isEnabled == true)

        store.toggleExpanded()
        #expect(store.command(.movePaneLeft)?.isEnabled == false, "Nothing moves while a pane is expanded")
        let before = store.tab?.layout
        store.movePane(toward: .left)
        #expect(store.tab?.layout == before)
    }

    @MainActor
    @Test func movingIsOffWithoutSplits() {
        var configuration = PaneConfiguration()
        configuration.allowsSplits = false
        let store = PaneStore<String>(configuration: configuration)
        store.open("a")
        #expect(store.command(.movePaneLeft) == nil)
    }
}
