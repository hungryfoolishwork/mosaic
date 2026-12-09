import Foundation
import SwiftUI
import Testing

@testable import PaneKit

@Suite struct PaneHistoryTests {

    @Test func pushingDropsForwardEntries() {
        var history = PaneHistory("a")
        history.push("b")
        history.push("c")
        let result1 = history.goBack()
        #expect(result1)
        let result2 = history.goBack()
        #expect(result2)
        #expect(history.current == "a")
        #expect(history.canGoForward)

        history.push("d")
        #expect(history.entries == ["a", "d"])
        #expect(!history.canGoForward)
    }

    @Test func backAndForwardStopAtTheEnds() {
        var history = PaneHistory("a")
        let result3 = history.goBack()
        #expect(!result3)
        let result4 = history.goForward()
        #expect(!result4)

        history.push("b")
        let result5 = history.goBack()
        #expect(result5)
        let result6 = history.goForward()
        #expect(result6)
        #expect(history.current == "b")
    }

    @Test func pushingTheCurrentRouteDoesNothing() {
        var history = PaneHistory("a")
        history.push("a")
        #expect(history.entries == ["a"])
    }

    @Test func oldEntriesAreDroppedPastTheLimit() {
        var history = PaneHistory(0)
        for value in 1...(PaneHistory<Int>.limit + 10) {
            history.push(value)
        }
        #expect(history.entries.count == PaneHistory<Int>.limit)
        #expect(history.current == PaneHistory<Int>.limit + 10)
        #expect(history.entries.first == 11)
    }

    @Test func anEmptyHistoryTakesItsFirstRoute() {
        var history = PaneHistory<String>()
        #expect(history.current == nil)
        #expect(!history.canGoBack)
        #expect(!history.canGoForward)
        let moved = history.goBack()
        #expect(!moved)

        history.push("a")
        #expect(history.entries == ["a"])
        #expect(history.current == "a")
        #expect(!history.canGoBack, "There is nothing before the first route")

        var replaced = PaneHistory<String>()
        replaced.replaceCurrent(with: "b")
        #expect(replaced.entries == ["b"])
    }

    @Test func decodingKeepsAnEmptyHistoryAndClampsTheIndex() throws {
        let empty = Data(#"{"entries":[],"index":3}"#.utf8)
        let decoded = try JSONDecoder().decode(PaneHistory<String>.self, from: empty)
        #expect(decoded.current == nil)
        #expect(decoded.index == 0)
        let outOfRange = Data(#"{"entries":["a","b"],"index":9}"#.utf8)
        #expect(try JSONDecoder().decode(PaneHistory<String>.self, from: outOfRange).current == "b")
    }
}

@MainActor
@Suite struct PaneStoreTests {

    func makeStore(_ configuration: PaneConfiguration = PaneConfiguration()) -> PaneStore<String> {
        let store = PaneStore<String>(configuration: configuration)
        store.addWorkspace("one")
        return store
    }

    // MARK: Palette

    @Test func thePaletteListsOnlyTheBuiltInCommandsItIsGiven() {
        let store = makeStore()
        store.open("a")
        let own = [PaneCommandSection("Mine", commands: [PaneCommand(id: "mine", title: "Mine") {}])]

        let sections = store.paletteSections(
            builtIn: [.newTab, .commandPalette, .splitRight], commands: own,
            workspaceLabel: { PaneLabel($0) }, describe: { PaneDescription($0) }
        )
        #expect(sections.map(\.title) == ["", "Mine"])
        #expect(
            sections[0].commands.map(\.id) == ["panekit.newTab", "panekit.splitRight"],
            "In the order given, without the command that shows the palette"
        )

    }

    @Test func thePaletteListsTheBuiltInCommandsUnderHeadings() {
        let store = makeStore()
        store.open("a")
        store.addWorkspace("two", select: false)
        let command = { (id: String) in PaneCommand(id: id, title: id) {} }
        let own = [
            PaneCommandSection("Workspaces", commands: [command("close")]),
            PaneCommandSection("Navigation", commands: [command("up")]),
            PaneCommandSection("Mine", commands: [command("mine")]),
        ]

        let sections = store.paletteSections(
            commands: own, workspaceLabel: { PaneLabel($0) }, describe: { PaneDescription($0) }
        )
        #expect(sections.map(\.title) == ["Panes", "Tabs", "Navigation", "Mine", "Workspaces"])
        #expect(sections[0].commands.prefix(6).map(\.title) == [
            "Split Pane Left", "Split Pane Right", "Split Pane Up", "Split Pane Down", "Balance Panes", "Expand Pane",
        ])
        #expect(sections[1].commands.map(\.title) == ["New Tab", "Close Tab", "Rename Tab", "Next Tab", "Previous Tab"])

        // A section with a heading the palette already has joins it, after what is there. One for the
        // workspaces is the last, ahead of the workspaces to switch to.
        #expect(sections[2].commands.map(\.id) == ["panekit.back", "panekit.forward", "up"])
        #expect(sections[4].commands.map(\.title) == ["close", "Switch to one", "Switch to two"])

        // Every built-in command is under one heading or another, or its shortcut would do nothing.
        let listed = Set(sections.flatMap(\.commands).map(\.id))
        let missing = store.builtInCommands.map(\.id).filter { !listed.contains($0) }
        #expect(missing == ["panekit.commandPalette"])
    }

    @Test func thePaletteOffersTheOtherTabsAndWorkspaces() {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        store.addWorkspace("two", select: false)

        let sections = store.paletteSections(
            builtIn: [], commands: [], workspaceLabel: { PaneLabel($0.uppercased()) },
            describe: { PaneDescription("Title \($0)") }
        )
        #expect(sections.map(\.title) == ["", "Tabs", "Workspaces"])
        #expect(sections[1].commands.map(\.title) == ["Go to Title a", "Go to Title b"])
        #expect(sections[1].commands.map(\.isEnabled) == [true, false], "The selected tab is already showing")
        #expect(sections[2].commands.map(\.title) == ["Switch to ONE", "Switch to TWO"])
    }

    @Test func aTabIsTitledByItsNameThenItsPane() throws {
        let store = makeStore()
        store.newTab()
        var tab = try #require(store.tab)
        #expect(store.title(of: tab) { PaneDescription("Title \($0)") } == "New Tab")

        store.open("a")
        tab = try #require(store.tab)
        #expect(store.title(of: tab) { PaneDescription("Title \($0)") } == "Title a")

        store.renameTab(tab.id, to: "Mine")
        tab = try #require(store.tab)
        #expect(store.title(of: tab) { PaneDescription("Title \($0)") } == "Mine")
    }

    // MARK: Opening

    @Test func openingWithNoTabsCreatesOne() {
        let store = makeStore()
        store.open("a")
        #expect(store.workspace?.tabs.count == 1)
        #expect(store.focusedPane?.route == "a")
    }

    @Test func openingWithNoWorkspaceCreatesTheDefault() {
        let store = PaneStore<String>()
        store.open("a")
        #expect(store.workspace?.id == "default")
        #expect(store.focusedPane?.route == "a")
    }

    @Test func withoutADefaultWorkspaceNothingOpensUntilOneIsAdded() {
        var configuration = PaneConfiguration()
        configuration.defaultWorkspaceID = nil
        let store = PaneStore<String>(configuration: configuration)
        #expect(!store.hasWorkspace)
        #expect(store.command(.newTab)?.isEnabled == false)

        store.open("a")
        store.newTab()
        #expect(store.workspaces.isEmpty)

        store.addWorkspace("docs")
        #expect(store.hasWorkspace)
        #expect(store.command(.newTab)?.isEnabled == true)
        store.open("a")
        #expect(store.workspace?.id == "docs")
        #expect(store.focusedPane?.route == "a")
    }

    @Test func openingNavigatesTheFocusedPane() {
        let store = makeStore()
        store.open("a")
        store.open("b")
        #expect(store.tab?.panes.count == 1)
        #expect(store.focusedPane?.history.entries == ["a", "b"])

        store.goBack()
        #expect(store.focusedPane?.route == "a")
        store.goForward()
        #expect(store.focusedPane?.route == "b")
    }

    @Test func replacingARouteKeepsThePanesPlaceInItsHistory() throws {
        let store = makeStore()
        store.open("a")
        store.open("b")
        store.open("c")
        store.goBack()
        let first = try #require(store.focusedPane?.id)
        store.open("other", in: .split(.right))

        // The focused pane, when none is named.
        store.replaceRoute("other shown another way")
        #expect(store.focusedPane?.history.entries == ["other shown another way"])
        // A named pane changes where it is, with what is behind it and ahead of it as they were.
        store.replaceRoute("b shown another way", in: first)
        let pane = try #require(store.tab?.pane(first))
        #expect(pane.history.entries == ["a", "b shown another way", "c"])
        #expect(pane.route == "b shown another way")
        #expect(pane.history.canGoBack && pane.history.canGoForward)
        #expect(store.focusedPane?.id != first, "Focus stays where it was")

        // Going away and coming back finds the route the entry was left with.
        store.goBack(first)
        store.goForward(first)
        #expect(store.tab?.pane(first)?.route == "b shown another way")
    }

    @Test func openingFillsAnEmptyTab() {
        let store = makeStore()
        store.newTab()
        #expect(store.tab?.isEmpty == true)

        store.open("a")
        #expect(store.workspace?.tabs.count == 1)
        #expect(store.focusedPane?.route == "a")
    }

    @Test func openingInANewTabOrASplit() {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        #expect(store.workspace?.tabs.count == 2)
        #expect(store.focusedPane?.route == "b")

        store.open("c", in: .split(.down))
        #expect(store.tab?.panes.map(\.route) == ["b", "c"])
        #expect(store.focusedPane?.route == "c")
    }

    @Test func openingFromAPaneTargetsThatPane() throws {
        let store = makeStore()
        store.open("a")
        let first = try #require(store.focusedPane?.id)
        store.split(.right)
        #expect(store.focusedPane?.id != first)

        store.open("b", from: first)
        #expect(store.tab?.pane(first)?.route == "b")
        #expect(store.focusedPane?.id == first)
    }

    // MARK: Panes

    @Test func splittingOpensAnEmptyPaneAndFocusesIt() throws {
        let store = makeStore()
        store.open("a")
        let first = try #require(store.focusedPane?.id)
        store.split(.right)

        #expect(store.tab?.panes.map(\.route) == ["a", nil])
        #expect(store.focusedPane?.id != first)
        #expect(store.focusedPane?.isEmpty == true)
        #expect(store.tab?.layout?.paneIDs.first == first)
        #expect(store.tab?.isEmpty == false, "A tab holding an empty pane is not an empty tab")
    }

    @Test func aTabKeepsItsTitlePaneWhileANewPaneIsEmpty() throws {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .split(.right))
        store.open("c", in: .split(.right))
        store.focusNeighbor(.left)
        #expect(store.tab?.titlePane?.route == "b")

        store.split(.right)
        #expect(store.focusedPane?.isEmpty == true)
        #expect(store.tab?.titlePane?.route == "b", "The pane that was split still titles the tab")

        store.open("d")
        #expect(store.tab?.titlePane?.route == "d")

        let alone = makeStore()
        alone.open("a")
        alone.split(.left)
        #expect(alone.tab?.titlePane?.route == "a", "With nothing before the empty pane, the one after it is used")
        alone.closePane(try #require(alone.tab?.layout?.paneIDs.last))
        #expect(alone.tab?.titlePane == nil)
    }

    @Test func splittingRepeatsTheRouteWithoutAPalette() {
        var configuration = PaneConfiguration()
        configuration.showsCommandPalette = false
        let store = makeStore(configuration)
        store.open("a")
        store.split(.right)

        #expect(store.tab?.panes.map(\.route) == ["a", "a"], "Nothing could fill an empty pane")
    }

    @Test func openingFillsAnEmptyPane() throws {
        let store = makeStore()
        store.open("a")
        store.split(.right)
        let second = try #require(store.focusedPane?.id)

        store.open("b")
        #expect(store.tab?.panes.count == 2)
        #expect(store.focusedPane?.id == second)
        #expect(store.focusedPane?.history.entries == ["b"])
        #expect(store.command(.back)?.isEnabled == false)

        store.open("c")
        store.goBack()
        #expect(store.focusedPane?.route == "b")
    }

    @Test func anEmptyPaneShowsThePaletteWhileItHasFocus() throws {
        let store = makeStore()
        store.open("a")
        let first = try #require(store.focusedPane?.id)
        #expect(!store.showsPaletteInPlace)

        store.togglePalette()
        store.split(.right)
        #expect(store.showsPaletteInPlace)
        #expect(!store.isPalettePresented, "The palette over the panes gives way to the one in the new pane")

        store.togglePalette()
        #expect(!store.isPalettePresented, "The palette is already showing in the pane")

        store.focus(first)
        #expect(!store.showsPaletteInPlace)
        store.togglePalette()
        #expect(store.isPalettePresented)
    }

    @Test func aPromptInAnEmptyPaneStaysInThePane() throws {
        let store = makeStore()
        store.open("a")
        store.split(.right)
        let rename = try #require(store.command(.renameTab))

        store.run(rename)
        #expect(store.palettePromptID == rename.id)
        #expect(!store.isPalettePresented)
    }

    @Test func anEmptyPaneRoundTripsThroughCoding() throws {
        let store = makeStore()
        store.open("a")
        store.split(.down)

        let data = try JSONEncoder().encode(store.state)
        let restored = try JSONDecoder().decode(PaneState<String>.self, from: data)
        #expect(restored == store.state)
        #expect(restored.workspaces.first?.selectedTab?.focusedPane?.isEmpty == true)
    }

    @Test func focusMovesBetweenNeighbors() throws {
        let store = makeStore()
        store.open("a")
        let first = try #require(store.focusedPane?.id)
        store.split(.right)
        let second = try #require(store.focusedPane?.id)

        store.focusNeighbor(.left)
        #expect(store.focusedPane?.id == first)
        store.focusNeighbor(.left)
        #expect(store.focusedPane?.id == first)
        store.focusNeighbor(.right)
        #expect(store.focusedPane?.id == second)
    }

    @Test func closingAPaneFocusesTheOneBeforeIt() throws {
        let store = makeStore()
        store.open("a")
        store.split(.right)
        let second = try #require(store.focusedPane?.id)
        store.split(.right)
        #expect(store.tab?.panes.count == 3)

        store.closePane()
        #expect(store.tab?.panes.count == 2)
        #expect(store.focusedPane?.id == second)

        let first = try #require(store.tab?.layout?.paneIDs.first)
        store.closePane(first)
        #expect(store.focusedPane?.id == second, "Closing an unfocused pane leaves focus alone")
    }

    @Test func closingTheLastPaneClosesTheTab() {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        store.closePane()
        #expect(store.workspace?.tabs.count == 1)
        #expect(store.focusedPane?.route == "a")

        store.closePane()
        #expect(store.workspace?.tabs.isEmpty == true)
        #expect(store.tab == nil)
    }

    @Test func closingThePaneOfAnEmptyTabClosesTheTab() {
        let store = makeStore()
        store.open("a")
        store.newTab()
        #expect(store.tab?.isEmpty == true)
        #expect(store.command(.closePane)?.isEnabled == true)

        store.closePane()
        #expect(store.workspace?.tabs.count == 1)
        #expect(store.focusedPane?.route == "a")
    }

    @Test func anOnlyTabThatIsEmptyLeavesCloseToTheWindow() {
        let store = makeStore()
        store.newTab()
        #expect(store.tab?.isEmpty == true)
        #expect(store.command(.closePane)?.isEnabled == false)
    }

    @Test func expandingHidesTheOtherPanesUntilFocusMoves() throws {
        let store = makeStore()
        store.open("a")
        let first = try #require(store.focusedPane?.id)

        store.toggleExpanded()
        #expect(store.tab?.expandedPaneID == nil, "A lone pane has nothing to expand over")

        store.split(.right)
        let second = try #require(store.focusedPane?.id)
        store.toggleExpanded()
        #expect(store.tab?.expandedPaneID == second)
        #expect(store.tab?.arrangement(in: .init(x: 0, y: 0, width: 100, height: 100), spacing: 8).frames.count == 1)

        store.focus(first)
        #expect(store.tab?.expandedPaneID == nil)

        store.toggleExpanded(second)
        store.closePane(first)
        #expect(store.tab?.expandedPaneID == nil)
    }

    // MARK: Tabs

    @Test func newTabsGoAfterTheSelectedTab() throws {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        let first = try #require(store.workspace?.tabs.first?.id)

        store.selectTab(first)
        store.newTab("c")
        #expect(store.workspace?.tabs.map { $0.focusedPane?.route } == ["a", "c", "b"])
    }

    @Test func closingATabSelectsItsNeighbor() {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        store.open("c", in: .newTab)

        store.closeTab()
        #expect(store.focusedPane?.route == "b")
        store.selectPreviousTab()
        store.closeTab()
        #expect(store.focusedPane?.route == "b")
    }

    @Test func tabSelectionWrapsAround() {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        store.selectNextTab()
        #expect(store.focusedPane?.route == "a")
        store.selectPreviousTab()
        #expect(store.focusedPane?.route == "b")
    }

    @Test func renamingATabAndClearingTheName() throws {
        let store = makeStore()
        store.open("a")
        let tab = try #require(store.tab?.id)

        store.renameTab(tab, to: "  Reading  ")
        #expect(store.tab?.customTitle == "Reading")
        store.renameTab(tab, to: "  ")
        #expect(store.tab?.customTitle == nil)
    }

    // MARK: Workspaces

    @Test func eachWorkspaceKeepsItsOwnTabs() {
        let store = makeStore()
        store.open("a")
        store.addWorkspace("two")
        #expect(store.tab == nil)

        store.open("b")
        store.selectWorkspace("one")
        #expect(store.focusedPane?.route == "a")
        store.selectWorkspace("two")
        #expect(store.focusedPane?.route == "b")

        store.removeWorkspace("two")
        #expect(store.workspace?.id == "one")
    }

    // MARK: Configuration

    @Test func withoutTabsEverythingStaysInOneTab() {
        var configuration = PaneConfiguration()
        configuration.showsTabs = false
        let store = makeStore(configuration)

        store.open("a")
        store.open("b", in: .newTab)
        store.newTab("c")
        #expect(store.workspace?.tabs.count == 1)
        #expect(store.focusedPane?.history.entries == ["a", "b", "c"])

        store.closePane()
        #expect(store.workspace?.tabs.count == 1, "The implicit tab stays, empty")
        #expect(store.tab?.isEmpty == true)
        #expect(store.command(.newTab) == nil)
    }

    @Test func withoutSplitsASplitRequestNavigatesInstead() {
        var configuration = PaneConfiguration()
        configuration.allowsSplits = false
        let store = makeStore(configuration)

        store.open("a")
        store.split(.right)
        store.open("b", in: .split(.right))
        #expect(store.tab?.panes.count == 1)
        #expect(store.focusedPane?.route == "b")
        #expect(store.command(.splitRight) == nil)
        #expect(store.command(.closePane) != nil)
    }

    // MARK: Sizes

    /// The shares of the selected tab's outermost split, rounded to three places.
    func shares(_ store: PaneStore<String>) -> [Double] {
        guard case .split(let split) = store.tab?.layout else { return [] }
        return split.shares.map { ($0 * 1000).rounded() / 1000 }
    }

    /// Drags the first divider of the selected tab's outermost split, as the view does.
    func resizeFirstDivider(of store: PaneStore<String>, to share: Double) throws {
        let tab = try #require(store.tab)
        guard case .split(let split) = tab.layout else {
            Issue.record("Expected a split")
            return
        }
        store.resize(tab: tab.id, split: split.id, divider: 0, to: share, minimum: 0.1)
    }

    @Test(arguments: [PaneBuiltInCommand.splitRight, .splitLeft, .splitDown, .splitUp])
    func splittingGivesTheNewPaneAnEqualShareOfItsRowOrColumn(command: PaneBuiltInCommand) {
        let store = makeStore()
        store.open("a")
        store.command(command)?.action()
        #expect(shares(store) == [0.5, 0.5])
        store.command(command)?.action()
        #expect(shares(store) == [0.333, 0.333, 0.333], "Not half of the pane that was split")
        store.command(command)?.action()
        #expect(shares(store) == [0.25, 0.25, 0.25, 0.25])
    }

    @Test func openingBesideAPaneGivesTheNewPaneAnEqualShare() throws {
        // What Open to the Right and Open Below ask for, from the pane that lists the file.
        let store = makeStore()
        store.open("a")
        let a = try #require(store.focusedPane?.id)
        store.open("b", in: .split(.right), from: a)
        store.open("c", in: .split(.right), from: a)
        #expect(store.tab?.panes.count == 3)
        #expect(shares(store) == [0.333, 0.333, 0.333])

        store.newTab("a")
        let top = try #require(store.focusedPane?.id)
        store.open("b", in: .split(.down), from: top)
        store.open("c", in: .split(.down), from: top)
        #expect(shares(store) == [0.333, 0.333, 0.333])
    }

    @Test func aRowSizedByHandKeepsItsProportionsWhenItIsSplit() throws {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .split(.right))
        try resizeFirstDivider(of: store, to: 0.7)
        #expect(shares(store) == [0.7, 0.3])

        store.split(.right)
        #expect(shares(store) == [0.467, 0.2, 0.333])
    }

    @Test func closingAPaneGivesItsShareToTheRest() throws {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .split(.right))
        store.open("c", in: .split(.right))
        #expect(shares(store) == [0.333, 0.333, 0.333])

        store.closePane()
        #expect(store.tab?.panes.map(\.route) == ["a", "b"])
        #expect(shares(store) == [0.5, 0.5])
    }

    // MARK: Balancing

    @Test func balancingEvensOutTheSelectedTab() throws {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .split(.right))
        store.open("c", in: .split(.right))
        try resizeFirstDivider(of: store, to: 0.6)
        let uneven = try #require(store.tab)
        #expect(shares(store) != [0.333, 0.333, 0.333])

        // Another tab is left as it is.
        store.newTab("d")
        store.open("e", in: .split(.down))
        try resizeFirstDivider(of: store, to: 0.8)
        store.command(.balancePanes)?.action()
        #expect(shares(store) == [0.5, 0.5])
        #expect(store.workspace?.tab(uneven.id) == uneven)

        store.selectTab(uneven.id)
        store.command(.balancePanes)?.action()
        #expect(shares(store) == [0.333, 0.333, 0.333])
        #expect(store.tab?.panes == uneven.panes, "The panes and what they show are untouched")
        #expect(store.tab?.focusedPaneID == uneven.focusedPaneID)
    }

    @Test func balancingNeedsTwoPanesInTheSplit() throws {
        let store = makeStore()
        #expect(store.command(.balancePanes)?.title == "Balance Panes")
        #expect(store.command(.balancePanes)?.isEnabled == false, "There is no tab")

        store.newTab()
        #expect(store.command(.balancePanes)?.isEnabled == false, "The tab is empty")
        store.open("a")
        #expect(store.command(.balancePanes)?.isEnabled == false)
        store.open("b", in: .split(.right))
        #expect(store.command(.balancePanes)?.isEnabled == true)

        // A floating pane is not in the split, so one pane there with another floating has nothing to balance.
        store.toggleFloating()
        #expect(store.tab?.panes.count == 2)
        #expect(store.command(.balancePanes)?.isEnabled == false)
        store.balancePanes()
        #expect(store.tab?.layout == .pane(try #require(store.tab?.tiledPaneIDs.first)))
    }

    @Test func withoutSplitsThereIsNothingToBalance() throws {
        var configuration = PaneConfiguration()
        let store = makeStore(configuration)
        store.open("a")
        store.open("b", in: .split(.right))
        try resizeFirstDivider(of: store, to: 0.7)

        // A layout made while splits were on, such as one from another device, stays as it is.
        configuration.allowsSplits = false
        store.configuration = configuration
        #expect(store.command(.balancePanes) == nil)
        #expect(!store.builtInCommands.contains { $0.id == PaneBuiltInCommand.balancePanes.commandID })
        store.balancePanes()
        #expect(shares(store) == [0.7, 0.3])
    }

    @Test func balancingLeavesFloatingAndMinimizedPanesAlone() throws {
        let store = makeStore()
        store.paneAreaSize = CGSize(width: 1000, height: 800)
        for route in ["a", "b", "c", "d", "e"] {
            store.open(route, in: .split(.right))
        }
        try resizeFirstDivider(of: store, to: 0.5)
        let id = { (route: String) in try #require(store.tab?.panes.first { $0.route == route }?.id) }
        let (d, e) = (try id("d"), try id("e"))

        // "d" floats, and "e" is minimized. That leaves "a", "b" and "c" in the split.
        store.toggleFloating(d)
        store.toggleFloating(e)
        store.minimize(e)
        store.focus(try id("a"))
        let floats = try #require(store.tab?.floats)
        #expect(floats.map(\.isMinimized) == [false, true])
        #expect(shares(store) != [0.333, 0.333, 0.333])

        #expect(store.command(.balancePanes)?.isEnabled == true)
        store.command(.balancePanes)?.action()
        #expect(shares(store) == [0.333, 0.333, 0.333], "The three in the split, around the two that are not")
        #expect(store.tab?.floats == floats, "Where they float, in what order, and which is put away")
        #expect(store.tab?.minimizedPanes.map(\.route) == ["e"])
        #expect(store.focusedPane?.route == "a")
    }

    @Test func balancingUnderAnExpandedPaneKeepsItExpanded() throws {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .split(.right))
        store.open("c", in: .split(.down))
        try resizeFirstDivider(of: store, to: 0.8)
        let c = try #require(store.focusedPane?.id)
        store.toggleExpanded()
        #expect(store.tab?.expandedPaneID == c)

        #expect(store.command(.balancePanes)?.isEnabled == true)
        store.command(.balancePanes)?.action()
        #expect(store.tab?.expandedPaneID == c)
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        #expect(store.tab?.arrangement(in: bounds, spacing: 0).frames == [c: bounds], "It still fills the tab")

        // The others come back to a balanced split.
        store.toggleExpanded()
        #expect(shares(store) == [0.5, 0.5])
        let frames = try #require(store.tab?.arrangement(in: bounds, spacing: 0).frames)
        #expect(frames[c] == CGRect(x: 500, y: 400, width: 500, height: 400))
    }

    @Test func balancingADividerEvensItsTwoSides() throws {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .split(.right))
        store.open("c", in: .split(.right))
        try resizeFirstDivider(of: store, to: 0.5)
        #expect(shares(store) == [0.5, 0.167, 0.333])

        let tab = try #require(store.tab)
        guard case .split(let split) = tab.layout else { return }
        store.balance(tab: tab.id, split: split.id, divider: 0)
        #expect(shares(store) == [0.333, 0.333, 0.333])
    }

    @Test func noTwoBuiltInCommandsAnswerToTheSameShortcut() {
        let keymap = PaneKeymap()
        var owners: [String: [PaneBuiltInCommand]] = [:]
        for command in PaneBuiltInCommand.allCases {
            for shortcut in [keymap[command]].compactMap({ $0 }) + keymap[alternates: command] {
                owners[PaneShortcutGlyphs.glyphs(for: shortcut).joined(), default: []].append(command)
            }
        }
        #expect(owners.filter { $0.value.count > 1 }.isEmpty)
        #expect(owners["⌃⌘="] == [.balancePanes])
    }

    // MARK: Commands

    @Test func commandsReflectTheState() {
        let store = makeStore()
        #expect(store.command(.splitRight)?.isEnabled == false)
        #expect(store.command(.back)?.isEnabled == false)

        store.open("a")
        store.open("b")
        #expect(store.command(.splitRight)?.isEnabled == true)
        #expect(store.command(.back)?.isEnabled == true)
        #expect(store.command(.focusRight)?.isEnabled == false)

        store.command(.splitRight)?.action()
        #expect(store.tab?.panes.count == 2)
        #expect(store.command(.focusLeft)?.isEnabled == true)
        #expect(store.command(.expandPane)?.title == "Expand Pane")

        store.command(.expandPane)?.action()
        #expect(store.command(.expandPane)?.title == "Restore Panes")
    }

    @Test func panesSplitInEveryDirection() {
        let store = makeStore()
        store.open("a")
        let first = store.focusedPane?.id

        store.command(.splitLeft)?.action()
        #expect(store.tab?.panes.count == 2)
        #expect(store.focusedPane?.id != first, "The new pane takes focus")
        #expect(store.command(.focusRight)?.isEnabled == true)
        #expect(store.command(.focusLeft)?.isEnabled == false)

        store.command(.splitUp)?.action()
        #expect(store.tab?.panes.count == 3)
        #expect(store.command(.focusDown)?.isEnabled == true)
        #expect(store.command(.focusUp)?.isEnabled == false)
    }

    @Test func aCommandThatNeedsInputOpensItsPrompt() throws {
        let store = makeStore()
        store.open("a")
        let rename = try #require(store.command(.renameTab))
        #expect(rename.id == PaneBuiltInCommand.renameTab.commandID)

        store.run(rename)
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == rename.id)
        #expect(store.renamingTabID == nil)

        let prompt = try #require(rename.prompt?())
        try prompt.submit?("  Session ")
        #expect(store.tab?.customTitle == "Session")
        try prompt.submit?("")
        #expect(store.tab?.customTitle == nil, "An empty name goes back to following the pane")

        store.dismissPalette()
        #expect(!store.isPalettePresented)
        #expect(store.palettePromptID == nil)
    }

    @Test func anEmptyTabShowsAPromptInPlace() {
        let store = makeStore()
        store.togglePalette()
        #expect(!store.isPalettePresented, "An empty tab already shows the palette")

        var ran = false
        let choose = PaneCommand(id: "choose", title: "Choose", prompt: { PaneCommandPrompt() })
        store.run(choose)
        #expect(store.palettePromptID == "choose")
        #expect(!store.isPalettePresented)

        store.run(PaneCommand(id: "off", title: "Off", isEnabled: false) { ran = true })
        #expect(!ran, "A command that can't run is ignored")

        // Filling the tab some other way leaves the prompt behind. It doesn't come back with the palette.
        store.open("a")
        store.togglePalette()
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == nil)
        store.togglePalette()
        #expect(!store.isPalettePresented)
    }

    @Test func aCommandThatOnlyOffersChoicesIsASubmenuInAMenu() throws {
        var serif = PaneCommand(id: "serif", title: "Serif") {}
        serif.isChosen = true
        let sans = PaneCommand(id: "sans", title: "Sans", icon: .symbol("textformat")) {}
        let theme = PaneCommand(id: "theme", title: "Theme") {
            PaneCommandPrompt(sections: [
                PaneCommandSection(commands: [serif, sans]), PaneCommandSection("Empty", commands: []),
            ])
        }

        // The choices are listed, without the sections that have none, and the one in use is ticked.
        let submenu = try #require(theme.submenu)
        #expect(submenu.map { $0.commands.map(\.id) } == [["serif", "sans"]])
        let symbol = { (command: PaneCommand) -> String? in
            if case .symbol(let name, _) = command.listIcon?.source { name } else { nil }
        }
        #expect(symbol(serif) == "checkmark" && symbol(sans) == "textformat")

        // A command that acts at once, one that takes text, and one with nothing to choose are items.
        let rename = PaneCommand(id: "rename", title: "Rename") { PaneCommandPrompt(submit: { _ in }) }
        let empty = PaneCommand(id: "empty", title: "Empty") { PaneCommandPrompt() }
        #expect(serif.submenu == nil && rename.submenu == nil && empty.submenu == nil)
    }

    @Test func withoutThePaletteRenamingHappensInTheTabBar() throws {
        var configuration = PaneConfiguration()
        configuration.showsCommandPalette = false
        let store = makeStore(configuration)
        store.open("a")

        let rename = try #require(store.command(.renameTab))
        #expect(rename.prompt == nil)
        store.run(rename)
        #expect(store.renamingTabID == store.tab?.id)
        #expect(!store.isPalettePresented)

        store.togglePalette()
        #expect(!store.isPalettePresented)
    }

    @Test func splittingRightAndDownAlsoAnswerToCommandD() {
        let store = makeStore()
        #expect(store.command(.splitRight)?.alternateShortcuts == [KeyboardShortcut("d", modifiers: .command)])
        #expect(store.command(.splitDown)?.alternateShortcuts == [KeyboardShortcut("d", modifiers: [.command, .shift])])
        #expect(store.command(.splitLeft)?.alternateShortcuts == [])
        // The arrow shortcuts are still the ones shown.
        #expect(store.command(.splitRight)?.shortcut == KeyboardShortcut(.rightArrow, modifiers: [.command, .shift]))
    }

    @Test func alternateShortcutsCanBeChangedOnTheirOwn() {
        var configuration = PaneConfiguration()
        configuration.keymap[.splitRight] = nil
        configuration.keymap[alternates: .splitDown] = []
        configuration.keymap[alternates: .closeTab] = [KeyboardShortcut("k", modifiers: .command)]
        let store = makeStore(configuration)
        #expect(store.command(.splitRight)?.shortcut == nil)
        #expect(store.command(.splitRight)?.alternateShortcuts.count == 1)
        #expect(store.command(.splitDown)?.alternateShortcuts == [])
        #expect(store.command(.closeTab)?.alternateShortcuts == [KeyboardShortcut("k", modifiers: .command)])
    }

    // MARK: Top bar

    @Test func theTopBarHidesWhileOneTabHasPanes() {
        var configuration = PaneConfiguration()
        configuration.hidesTopBarForSingleTab = true
        let store = makeStore(configuration)
        // Nothing open: the bar stays, with no tabs to list.
        #expect(store.showsTopBar)
        #expect(!store.showsTabBar)

        store.open("a")
        #expect(!store.showsTopBar)
        store.split(.right)
        #expect(!store.showsTopBar)

        store.newTab()
        #expect(store.showsTopBar)
        #expect(store.showsTabBar)

        // Down to one tab again, and that tab is empty, so there is no pane to take the bar's place.
        store.closeOtherTabs(keeping: store.tab!.id)
        #expect(store.showsTopBar)
        #expect(!store.showsTabBar)

        store.open("b")
        #expect(!store.showsTopBar)
    }

    @Test func aTabBeingRenamedInTheTabBarBringsTheBarBack() {
        var configuration = PaneConfiguration()
        configuration.hidesTopBarForSingleTab = true
        let store = makeStore(configuration)
        store.open("a")
        #expect(!store.showsTopBar)

        store.beginRenamingTab()
        #expect(store.showsTopBar)
        #expect(store.showsTabBar)
        store.renamingTabID = nil
        #expect(!store.showsTopBar)
    }

    @Test func theTopBarStaysWhenItIsNotSetToHide() {
        var configuration = PaneConfiguration()
        configuration.hidesTopBarForSingleTab = false
        let store = makeStore(configuration)
        store.open("a")
        #expect(store.showsTopBar)
        #expect(store.showsTabBar)

        // Without tabs the bar only holds the switcher, which has nowhere else to go.
        configuration.hidesTopBarForSingleTab = true
        configuration.showsTabs = false
        let untabbed = makeStore(configuration)
        untabbed.open("a")
        #expect(untabbed.showsTopBar)

        configuration.showsSwitcher = false
        #expect(!makeStore(configuration).showsTopBar)
    }

    @Test func theKeymapCanBeChanged() {
        var configuration = PaneConfiguration()
        configuration.keymap[.splitRight] = nil
        let store = makeStore(configuration)
        #expect(store.command(.splitRight)?.shortcut == nil)
        #expect(store.command(.splitDown)?.shortcut != nil)
    }

    @Test func stateSurvivesCoding() throws {
        let store = makeStore()
        store.open("a")
        store.split(.down)
        store.open("b", in: .newTab)

        let data = try JSONEncoder().encode(store.state)
        let restored = try JSONDecoder().decode(PaneState<String>.self, from: data)
        #expect(restored == store.state)
    }
}

@MainActor
@Suite struct PaneCommandFilterTests {

    func section(
        _ title: String, _ titles: [String], suggested: Bool = false, enabled: Bool = true
    ) -> PaneCommandSection {
        PaneCommandSection(title, commands: titles.map { title in
            PaneCommand(id: title, title: title, isEnabled: enabled, isSuggested: suggested) {}
        })
    }

    @Test func anEmptyQueryListsEverythingThatCanRun() {
        let sections = [
            section("", ["Split Pane Right"]),
            section("History", ["Back"], enabled: false),
            section("Tabs", ["Go to Notes"]),
        ]
        let results = PaneCommandFilter.results(in: sections, matching: " ")
        #expect(results.map(\.title) == ["", "Tabs"])
        #expect(results.flatMap(\.commands).map(\.title) == ["Split Pane Right", "Go to Notes"])
    }

    @Test func anEmptyTabListsTheSuggestions() {
        let sections = [
            section("", ["Split Pane Right"]),
            section("", ["New File"], suggested: true),
            section("Recents", ["Books"], suggested: true),
            section("Later", ["Archive"], suggested: true, enabled: false),
        ]
        let results = PaneCommandFilter.results(in: sections, matching: "", listing: .suggested)
        #expect(results.map(\.title) == ["", "Recents"])
        #expect(results.flatMap(\.commands).map(\.title) == ["New File", "Books"])

        // With nothing suggested, the palette lists what it would anywhere else.
        let plain = [section("", ["Split Pane Right"])]
        let fallback = PaneCommandFilter.results(in: plain, matching: "", listing: .suggested)
        #expect(fallback.flatMap(\.commands).map(\.title) == ["Split Pane Right"])
    }

    @Test func aQueryKeepsMatchesThatCannotRun() {
        let sections = [section("", ["Back"], enabled: false), section("", ["Books"])]
        let results = PaneCommandFilter.results(in: sections, matching: "b", listing: .suggested)
        #expect(results.first?.commands.map(\.title) == ["Back", "Books"])
    }

    @Test func aQuerySearchesEveryCommandAndRanksTheResults() {
        let sections = [
            // The two splits score the same, so they keep the order they were listed in.
            section("Shortcuts", ["Split Pane Left", "Split Pane Down", "Close Pane"]),
            section("Tabs", ["Go to Spring Notes"]),
        ]
        let results = PaneCommandFilter.results(in: sections, matching: "sp")
        #expect(results.count == 1)
        #expect(results.first?.title == "")
        #expect(results.first?.commands.map(\.title) == ["Split Pane Left", "Split Pane Down", "Go to Spring Notes", "Close Pane"])

        #expect(PaneCommandFilter.results(in: sections, matching: "zzz").isEmpty)
    }

    @Test func scoringFavorsPrefixesAndWordStarts() throws {
        let prefix = try #require(PaneCommandFilter.score("clo", in: "Close Pane"))
        let scattered = try #require(PaneCommandFilter.score("clo", in: "Command Palette Options"))
        #expect(prefix > scattered)

        #expect(PaneCommandFilter.score("spd", in: "Split Pane Down") != nil)
        #expect(PaneCommandFilter.score("xyz", in: "Split Pane Down") == nil)
        #expect(PaneCommandFilter.score("down split", in: "Split Pane Down") == nil)
    }

    @Test func keywordsMatchToo() {
        let command = PaneCommand(id: "a", title: "Books", keywords: ["library"]) {}
        let results = PaneCommandFilter.results(in: [PaneCommandSection("Recents", commands: [command])], matching: "lib")
        #expect(results.first?.commands.map(\.id) == ["a"])
    }
}

@Suite struct PaneTabReorderTests {

    func reorder(start: Int, current: Int? = nil, span: CGFloat = 100, translation: CGFloat) -> PaneTabReorder {
        PaneTabReorder(
            start: start, current: current ?? start, count: 4, pitch: 100, span: span, translation: translation
        )
    }

    @Test func aTabLandsInTheSlotItIsMostlyOver() {
        #expect(reorder(start: 1, translation: 40).target == 1)
        #expect(reorder(start: 1, translation: 60).target == 2)
        #expect(reorder(start: 1, translation: -60).target == 0)
        #expect(reorder(start: 3, translation: -260).target == 0)
    }

    @Test func aTabStaysWithinTheBar() {
        let pastTheEnd = reorder(start: 1, translation: 900)
        #expect(pastTheEnd.target == 3)
        #expect(pastTheEnd.offset(at: 1) == 200)

        let beforeTheStart = reorder(start: 1, translation: -900)
        #expect(beforeTheStart.target == 0)
        #expect(beforeTheStart.offset(at: 1) == -100)
    }

    @Test func theTabsBetweenMakeRoom() {
        let right = reorder(start: 0, translation: 210)
        #expect((0..<4).map(right.offset) == [210, -100, -100, 0])

        let left = reorder(start: 3, translation: -110)
        #expect((0..<4).map(left.offset) == [0, 0, 100, -110])
    }

    @Test func onceTheTabHasMovedOnlyTheDistanceLeftRemains() {
        // Dropped 10 points short of the third slot, after the stored order has caught up.
        let settled = reorder(start: 0, current: 2, translation: 190)
        #expect((0..<4).map(settled.offset) == [0, 0, -10, 0])
    }

    @Test func aWiderTabMovesTheOthersByItsOwnWidth() {
        // The dragged tab is 140 wide among tabs of 100. It passes them 100 at a time, and each steps aside 140.
        let wide = reorder(start: 0, span: 140, translation: 160)
        #expect(wide.target == 2)
        #expect((0..<4).map(wide.offset) == [160, -140, -140, 0])
    }

    @Test func withoutAWidthNothingMoves() {
        let unmeasured = PaneTabReorder(start: 1, current: 1, count: 3, pitch: 0, span: 0, translation: 50)
        #expect(unmeasured.target == 1)
        #expect((0..<3).map(unmeasured.offset) == [0, 0, 0])
    }
}

@Suite struct PaneTabLayoutTests {

    @Test func tabsAreFullWidthWhileThereIsRoom() {
        let layout = PaneTabLayout(count: 3, available: 500)
        #expect(!layout.isCrowded)
        #expect(layout.width == 140)
        #expect(layout.selectedWidth == 140)
        #expect(!layout.isCompact)
        #expect(!layout.scrolls)
        #expect(layout.contentWidth == PaneTabLayout.fullWidth(count: 3))
    }

    @Test func theSelectedTabStaysWideAndTheOthersShareTheRest() {
        // 140 for the selected tab and 4 for separators leaves 456 between four tabs.
        let layout = PaneTabLayout(count: 5, available: 600)
        #expect(layout.isCrowded)
        #expect(layout.selectedWidth == 140)
        #expect(layout.width == 114)
        #expect(!layout.isCompact, "There is still room for a close button")
        #expect(layout.contentWidth == 600)
        #expect(!layout.scrolls)
    }

    @Test func squeezedTabsGoCompact() {
        let layout = PaneTabLayout(count: 7, available: 600)
        let share: CGFloat = (600 - 140 - 6) / 6
        #expect(layout.width == share)
        #expect(layout.isCompact)
        #expect(!layout.scrolls)
    }

    @Test func theRowScrollsOnceTabsReachTheirMinimum() {
        let layout = PaneTabLayout(count: 12, available: 600)
        #expect(layout.width == 72)
        #expect(layout.selectedWidth == 140)
        let row: CGFloat = 140 + 11 * 72 + 11
        #expect(layout.contentWidth == row)
        #expect(layout.scrolls)
    }

    @Test func aBarNarrowerThanATabShrinksTheSelectedTab() {
        let layout = PaneTabLayout(count: 3, available: 100)
        #expect(layout.selectedWidth == 100)
        #expect(layout.width == 72)
        #expect(layout.scrolls)

        #expect(PaneTabLayout(count: 1, available: 30).selectedWidth == 72)
        #expect(PaneTabLayout(count: 0, available: 300).contentWidth == 0)
    }
}
