import CoreGraphics
import Foundation
import Testing

@testable import PaneKit

@Suite struct PaneSharingTests {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

    /// A tab with panes "a", "b" and "c" side by side, and "c" focused.
    func threePanes() -> PaneTab<String> {
        var tab = PaneTab<String>(route: "a")
        tab.addPane("b")
        tab.addPane("c")
        return tab
    }

    func id(_ route: String, in tab: PaneTab<String>) throws -> UUID {
        try #require(tab.panes.first { $0.route == route }?.id)
    }

    @Test func lookingAtATabDoesNotRearrangeIt() throws {
        var tab = threePanes()
        let (a, b, c) = (try id("a", in: tab), try id("b", in: tab), try id("c", in: tab))
        tab.floatPane(c, in: bounds)
        tab.addPane("d")
        let d = try id("d", in: tab)
        tab.floatPane(d, in: bounds)
        let shared = tab.shared

        tab.focus(a)
        #expect(tab.shared == shared)
        tab.toggleExpanded(b)
        #expect(tab.expandedPaneID == b && tab.shared == shared)
        // Focusing a floating pane brings it to the front, and minimizing one moves it in the list.
        tab.focus(c)
        #expect(tab.floats.map(\.id) == [d, c] && tab.shared == shared)
        tab.minimizePane(d)
        tab.minimizePane(c)
        #expect(tab.minimizedPanes.count == 2 && tab.shared == shared)
        tab.focus(d)
        tab.focusNeighbor(.left, in: bounds)
        #expect(tab.shared == shared)

        // Each of these is a change to the arrangement.
        var changed = tab
        changed.setFloatFrame(CGRect(x: 10, y: 10, width: 300, height: 300), of: c, in: bounds)
        #expect(changed.shared != shared)
        changed = tab
        changed.dockPane(c)
        #expect(changed.shared != shared)
        changed = tab
        changed.updateHistory(of: a) { $0.push("elsewhere") }
        #expect(changed.shared != shared)
        changed = tab
        changed.closePane(b)
        #expect(changed.shared != shared)
        changed = tab
        changed.customTitle = "Notes"
        #expect(changed.shared != shared)
    }

    @Test func balancingIsSharedTheWayADividerDragIs() throws {
        var mine = threePanes()
        var theirs = mine
        let (a, b) = (try id("a", in: mine), try id("b", in: mine))
        guard case .split(let split) = mine.layout else {
            Issue.record("Expected a split")
            return
        }

        // A drag changes what is shared, so it is offered to the host. So does the balance that undoes it.
        let even = mine.shared
        mine.resize(split: split.id, divider: 0, to: 0.6)
        let dragged = mine.shared
        #expect(dragged != even)
        theirs.adopt(dragged)
        #expect(theirs.layout == mine.layout)

        let balanced = mine.balancePanes()
        #expect(balanced)
        #expect(mine.shared != dragged)
        #expect(mine.shared == even, "The same splits, by ID, with the shares they started with")

        // The other client takes the balance and goes on looking at the tab as it was.
        theirs.focus(a)
        theirs.toggleExpanded(b)
        theirs.adopt(mine.shared)
        #expect(theirs.layout == mine.layout)
        #expect(theirs.focusedPaneID == b && theirs.expandedPaneID == b)

        // Balancing what is already balanced changes nothing, so there is nothing to offer.
        let again = mine.balancePanes()
        #expect(!again)
        #expect(mine.shared == even)
    }

    @Test func adoptingKeepsHowThisClientWasLooking() throws {
        var mac = threePanes()
        var phone = mac
        let (a, b) = (try id("a", in: mac), try id("b", in: mac))
        phone.focus(b)
        phone.toggleExpanded(b)

        // The Mac opens a fourth pane and goes somewhere new in the first.
        mac.addPane("d", beside: a, direction: .down)
        mac.updateHistory(of: a) { $0.push("a2") }
        phone.adopt(mac.shared)

        #expect(phone.shared == mac.shared)
        #expect(phone.focusedPaneID == b && phone.expandedPaneID == b)
        #expect(phone.pane(a)?.route == "a2")
        // And the Mac, adopting what the phone has, is where it was.
        let before = mac
        mac.adopt(phone.shared)
        #expect(mac == before)
    }

    @Test func focusMovesOnWhenItsPaneIsClosedElsewhere() throws {
        var mac = threePanes()
        var phone = mac
        let (a, b, c) = (try id("a", in: mac), try id("b", in: mac), try id("c", in: mac))
        #expect(phone.focusedPaneID == c)

        mac.closePane(c)
        phone.adopt(mac.shared)
        #expect(phone.focusedPaneID == b && phone.shared == mac.shared)

        phone.focus(a)
        mac.closePane(a)
        phone.adopt(mac.shared)
        #expect(phone.focusedPaneID == b && phone.panes.count == 1)

        // A tab with nothing in it has nothing to focus.
        mac.closePane(b)
        phone.adopt(mac.shared)
        #expect(phone.isEmpty && phone.focusedPaneID == nil)
    }

    @Test func eachClientPutsAwayItsOwnFloatingPanes() throws {
        var mac = threePanes()
        var other = mac
        let (b, c) = (try id("b", in: mac), try id("c", in: mac))

        mac.floatPane(c, in: bounds)
        mac.minimizePane(c)
        other.adopt(mac.shared)
        // It floats on the other Mac too, but it was only put away on the first.
        #expect(other.isFloating(c) && other.minimizedPanes.isEmpty)
        #expect(other.focusedPaneID == c)

        other.minimizePane(c)
        mac.focus(c)
        mac.setFloatFrame(CGRect(x: 40, y: 40, width: 320, height: 240), of: c, in: bounds)
        mac.floatPane(b, in: bounds)
        other.adopt(mac.shared)
        #expect(other.float(c)?.isMinimized == true && other.float(c)?.frame == mac.float(c)?.frame)
        // A pane that starts to float elsewhere arrives in front of the ones that show.
        #expect(other.floatFrames(in: bounds).map(\.id) == [b])
        #expect(other.shared == mac.shared)

        // Put back in the split elsewhere, it is no longer anybody's floating pane.
        mac.dockPane(c)
        other.adopt(mac.shared)
        #expect(!other.isFloating(c) && other.minimizedPanes.isEmpty)
    }

    @Test func eachClientKeepsItsOwnSelectedTab() throws {
        var mac = Workspace<String>(id: "w", tabs: [PaneTab(route: "one"), PaneTab(route: "two"), PaneTab(route: "three")])
        var phone = mac
        let ids = mac.tabs.map(\.id)
        phone.selectTab(ids[1])
        #expect(mac.shared == phone.shared)

        mac.addTab(PaneTab(route: "four"))
        phone.adopt(mac.shared)
        #expect(phone.tabs.count == 4 && phone.selectedTabID == ids[1])
        // A tab that arrives from elsewhere has a pane to focus when this client first looks at it.
        let arrived = try #require(phone.tabs.first { $0.panes.first?.route == "four" })
        #expect(arrived.focusedPane?.route == "four")

        mac.closeTab(ids[1])
        mac.moveTab(ids[2], to: 0)
        phone.adopt(mac.shared)
        #expect(phone.tabs.map(\.id) == mac.tabs.map(\.id))
        // The tab that was before the one that went, as the phone had them.
        #expect(phone.selectedTabID == arrived.id)
        #expect(phone.shared == mac.shared)
    }

    @Test func aSharedWorkspaceCrossesTheWire() throws {
        var mac = Workspace<String>(id: "w", tabs: [threePanes()])
        let c = try id("c", in: mac.tabs[0])
        mac.updateTab(mac.tabs[0].id) { $0.floatPane(c, in: bounds) }

        let data = try JSONEncoder().encode(mac.shared)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("focusedPaneID") && !text.contains("selectedTabID") && !text.contains("anchorPaneID"))

        let arrived = try JSONDecoder().decode(Workspace<String>.self, from: data)
        #expect(arrived == mac.shared)
        var phone = Workspace<String>(id: "w")
        phone.adopt(arrived)
        #expect(phone.shared == mac.shared)
        #expect(phone.selectedTab?.focusedPane?.route == "a")
        #expect(try JSONEncoder().encode(phone.shared).count == data.count)
    }
}
