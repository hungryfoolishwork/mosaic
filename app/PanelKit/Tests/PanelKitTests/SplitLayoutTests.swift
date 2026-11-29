import CoreGraphics
import Foundation
import Testing

@testable import PanelKit

@Suite struct SplitLayoutTests {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    /// `a` on top, with `b` and `c` side by side below it: the three-split mock.
    var threeSplits: SplitLayout {
        var layout = SplitLayout.panel(a)
        layout.insert(b, beside: a, direction: .down)
        layout.insert(c, beside: b, direction: .right)
        return layout
    }

    @Test func splittingAPanelCreatesAnEvenSplit() throws {
        var layout = SplitLayout.panel(a)
        let result1 = layout.insert(b, beside: a, direction: .right)
        #expect(result1)

        guard case .split(let split) = layout else {
            Issue.record("Expected a split")
            return
        }
        #expect(split.axis == .horizontal)
        #expect(split.children == [.panel(a), .panel(b)])
        #expect(split.shares == [0.5, 0.5])
    }

    @Test func splittingLeftOrUpPutsTheNewPanelFirst() {
        var layout = SplitLayout.panel(a)
        layout.insert(b, beside: a, direction: .left)
        #expect(layout.panelIDs == [b, a])

        layout.insert(c, beside: a, direction: .up)
        #expect(layout.panelIDs == [b, c, a])
    }

    @Test func splittingAlongTheSameAxisJoinsTheExistingSplit() {
        var layout = SplitLayout.panel(a)
        layout.insert(b, beside: a, direction: .right)
        layout.insert(c, beside: a, direction: .right)

        guard case .split(let split) = layout else {
            Issue.record("Expected a split")
            return
        }
        #expect(split.children == [.panel(a), .panel(c), .panel(b)])
        #expect(split.shares == [0.25, 0.25, 0.5])
    }

    @Test func splittingAcrossTheAxisNests() {
        #expect(threeSplits.panelIDs == [a, b, c])
        guard case .split(let outer) = threeSplits, case .split(let inner) = outer.children[1] else {
            Issue.record("Expected a nested split")
            return
        }
        #expect(outer.axis == .vertical)
        #expect(inner.axis == .horizontal)
    }

    @Test func insertingBesideAMissingPanelFails() {
        var layout = SplitLayout.panel(a)
        let result2 = layout.insert(b, beside: c, direction: .right)
        #expect(!result2)
        #expect(layout == .panel(a))
    }

    @Test func removingCollapsesASplitWithOneChild() {
        #expect(threeSplits.removing(c)?.panelIDs == [a, b])
        guard case .split(let split) = threeSplits.removing(c) else {
            Issue.record("Expected a split")
            return
        }
        #expect(split.children == [.panel(a), .panel(b)])
        #expect(SplitLayout.panel(a).removing(a) == nil)
    }

    @Test func removingMergesASplitIntoAParentOnTheSameAxis() {
        // a | (b over (c | d)), then b goes: the inner row joins the outer row.
        var layout = SplitLayout.panel(a)
        layout.insert(b, beside: a, direction: .right)
        layout.insert(c, beside: b, direction: .down)
        layout.insert(d, beside: c, direction: .right)

        guard case .split(let split) = layout.removing(b) else {
            Issue.record("Expected a split")
            return
        }
        #expect(split.axis == .horizontal)
        #expect(split.children == [.panel(a), .panel(c), .panel(d)])
        #expect(split.shares == [0.5, 0.25, 0.25])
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
        var layout = SplitLayout.panel(a)
        layout.insert(b, beside: a, direction: .right)
        layout.insert(c, beside: b, direction: .right)
        guard case .split(let split) = layout else { return }
        #expect(split.shares == [0.5, 0.25, 0.25])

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
        let split = SplitLayout.Split(axis: .horizontal, children: [.panel(a), .panel(b)], fractions: [0, 0])
        #expect(split.shares == [0.5, 0.5])
        let mismatched = SplitLayout.Split(axis: .horizontal, children: [.panel(a), .panel(b)], fractions: [1])
        #expect(mismatched.shares == [0.5, 0.5])
    }

    @Test func layoutSurvivesCoding() throws {
        let layout = threeSplits
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(SplitLayout.self, from: data) == layout)
    }
}
