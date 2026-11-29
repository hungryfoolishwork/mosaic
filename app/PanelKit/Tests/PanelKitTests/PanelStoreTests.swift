import Foundation
import Testing

@testable import PanelKit

@Suite struct PanelHistoryTests {

    @Test func pushingDropsForwardEntries() {
        var history = PanelHistory("a")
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
        var history = PanelHistory("a")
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
        var history = PanelHistory("a")
        history.push("a")
        #expect(history.entries == ["a"])
    }

    @Test func oldEntriesAreDroppedPastTheLimit() {
        var history = PanelHistory(0)
        for value in 1...(PanelHistory<Int>.limit + 10) {
            history.push(value)
        }
        #expect(history.entries.count == PanelHistory<Int>.limit)
        #expect(history.current == PanelHistory<Int>.limit + 10)
        #expect(history.entries.first == 11)
    }

    @Test func decodingRejectsAnEmptyHistoryAndClampsTheIndex() throws {
        let empty = Data(#"{"entries":[],"index":0}"#.utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(PanelHistory<String>.self, from: empty)
        }
        let outOfRange = Data(#"{"entries":["a","b"],"index":9}"#.utf8)
        #expect(try JSONDecoder().decode(PanelHistory<String>.self, from: outOfRange).current == "b")
    }
}

@MainActor
@Suite struct PanelStoreTests {

    func makeStore(_ configuration: PanelConfiguration = PanelConfiguration()) -> PanelStore<String> {
        let store = PanelStore<String>(configuration: configuration)
        store.addWorkspace("one")
        return store
    }

    // MARK: Opening

    @Test func openingWithNoTabsCreatesOne() {
        let store = makeStore()
        store.open("a")
        #expect(store.workspace?.tabs.count == 1)
        #expect(store.focusedPanel?.route == "a")
    }

    @Test func openingWithNoWorkspaceCreatesTheDefault() {
        let store = PanelStore<String>()
        store.open("a")
        #expect(store.workspace?.id == "default")
        #expect(store.focusedPanel?.route == "a")
    }

    @Test func openingNavigatesTheFocusedPanel() {
        let store = makeStore()
        store.open("a")
        store.open("b")
        #expect(store.tab?.panels.count == 1)
        #expect(store.focusedPanel?.history.entries == ["a", "b"])

        store.goBack()
        #expect(store.focusedPanel?.route == "a")
        store.goForward()
        #expect(store.focusedPanel?.route == "b")
    }

    @Test func openingFillsAnEmptyTab() {
        let store = makeStore()
        store.newTab()
        #expect(store.tab?.isEmpty == true)

        store.open("a")
        #expect(store.workspace?.tabs.count == 1)
        #expect(store.focusedPanel?.route == "a")
    }

    @Test func openingInANewTabOrASplit() {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        #expect(store.workspace?.tabs.count == 2)
        #expect(store.focusedPanel?.route == "b")

        store.open("c", in: .split(.down))
        #expect(store.tab?.panels.map(\.route) == ["b", "c"])
        #expect(store.focusedPanel?.route == "c")
    }

    @Test func openingFromAPanelTargetsThatPanel() throws {
        let store = makeStore()
        store.open("a")
        let first = try #require(store.focusedPanel?.id)
        store.split(.right)
        #expect(store.focusedPanel?.id != first)

        store.open("b", from: first)
        #expect(store.tab?.panel(first)?.route == "b")
        #expect(store.focusedPanel?.id == first)
    }

    // MARK: Panels

    @Test func splittingRepeatsTheRouteAndFocusesTheNewPanel() throws {
        let store = makeStore()
        store.open("a")
        let first = try #require(store.focusedPanel?.id)
        store.split(.right)

        #expect(store.tab?.panels.map(\.route) == ["a", "a"])
        #expect(store.focusedPanel?.id != first)
        #expect(store.tab?.layout?.panelIDs.first == first)
    }

    @Test func focusMovesBetweenNeighbors() throws {
        let store = makeStore()
        store.open("a")
        let first = try #require(store.focusedPanel?.id)
        store.split(.right)
        let second = try #require(store.focusedPanel?.id)

        store.focusNeighbor(.left)
        #expect(store.focusedPanel?.id == first)
        store.focusNeighbor(.left)
        #expect(store.focusedPanel?.id == first)
        store.focusNeighbor(.right)
        #expect(store.focusedPanel?.id == second)
    }

    @Test func closingAPanelFocusesTheOneBeforeIt() throws {
        let store = makeStore()
        store.open("a")
        store.split(.right)
        let second = try #require(store.focusedPanel?.id)
        store.split(.right)
        #expect(store.tab?.panels.count == 3)

        store.closePanel()
        #expect(store.tab?.panels.count == 2)
        #expect(store.focusedPanel?.id == second)

        let first = try #require(store.tab?.layout?.panelIDs.first)
        store.closePanel(first)
        #expect(store.focusedPanel?.id == second, "Closing an unfocused panel leaves focus alone")
    }

    @Test func closingTheLastPanelClosesTheTab() {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        store.closePanel()
        #expect(store.workspace?.tabs.count == 1)
        #expect(store.focusedPanel?.route == "a")

        store.closePanel()
        #expect(store.workspace?.tabs.isEmpty == true)
        #expect(store.tab == nil)
    }

    @Test func expandingHidesTheOtherPanelsUntilFocusMoves() throws {
        let store = makeStore()
        store.open("a")
        let first = try #require(store.focusedPanel?.id)

        store.toggleExpanded()
        #expect(store.tab?.expandedPanelID == nil, "A lone panel has nothing to expand over")

        store.split(.right)
        let second = try #require(store.focusedPanel?.id)
        store.toggleExpanded()
        #expect(store.tab?.expandedPanelID == second)
        #expect(store.tab?.arrangement(in: .init(x: 0, y: 0, width: 100, height: 100), spacing: 8).frames.count == 1)

        store.focus(first)
        #expect(store.tab?.expandedPanelID == nil)

        store.toggleExpanded(second)
        store.closePanel(first)
        #expect(store.tab?.expandedPanelID == nil)
    }

    // MARK: Tabs

    @Test func newTabsGoAfterTheSelectedTab() throws {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        let first = try #require(store.workspace?.tabs.first?.id)

        store.selectTab(first)
        store.newTab("c")
        #expect(store.workspace?.tabs.map { $0.focusedPanel?.route } == ["a", "c", "b"])
    }

    @Test func closingATabSelectsItsNeighbor() {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        store.open("c", in: .newTab)

        store.closeTab()
        #expect(store.focusedPanel?.route == "b")
        store.selectPreviousTab()
        store.closeTab()
        #expect(store.focusedPanel?.route == "b")
    }

    @Test func tabSelectionWrapsAround() {
        let store = makeStore()
        store.open("a")
        store.open("b", in: .newTab)
        store.selectNextTab()
        #expect(store.focusedPanel?.route == "a")
        store.selectPreviousTab()
        #expect(store.focusedPanel?.route == "b")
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
        #expect(store.focusedPanel?.route == "a")
        store.selectWorkspace("two")
        #expect(store.focusedPanel?.route == "b")

        store.removeWorkspace("two")
        #expect(store.workspace?.id == "one")
    }

    // MARK: Configuration

    @Test func withoutTabsEverythingStaysInOneTab() {
        var configuration = PanelConfiguration()
        configuration.showsTabs = false
        let store = makeStore(configuration)

        store.open("a")
        store.open("b", in: .newTab)
        store.newTab("c")
        #expect(store.workspace?.tabs.count == 1)
        #expect(store.focusedPanel?.history.entries == ["a", "b", "c"])

        store.closePanel()
        #expect(store.workspace?.tabs.count == 1, "The implicit tab stays, empty")
        #expect(store.tab?.isEmpty == true)
        #expect(store.command(.newTab) == nil)
    }

    @Test func withoutSplitsASplitRequestNavigatesInstead() {
        var configuration = PanelConfiguration()
        configuration.allowsSplits = false
        let store = makeStore(configuration)

        store.open("a")
        store.split(.right)
        store.open("b", in: .split(.right))
        #expect(store.tab?.panels.count == 1)
        #expect(store.focusedPanel?.route == "b")
        #expect(store.command(.splitRight) == nil)
        #expect(store.command(.closePanel) != nil)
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
        #expect(store.tab?.panels.count == 2)
        #expect(store.command(.focusLeft)?.isEnabled == true)
        #expect(store.command(.expandPanel)?.title == "Expand Panel")

        store.command(.expandPanel)?.action()
        #expect(store.command(.expandPanel)?.title == "Restore Panels")
    }

    @Test func panelsSplitInEveryDirection() {
        let store = makeStore()
        store.open("a")
        let first = store.focusedPanel?.id

        store.command(.splitLeft)?.action()
        #expect(store.tab?.panels.count == 2)
        #expect(store.focusedPanel?.id != first, "The new panel takes focus")
        #expect(store.command(.focusRight)?.isEnabled == true)
        #expect(store.command(.focusLeft)?.isEnabled == false)

        store.command(.splitUp)?.action()
        #expect(store.tab?.panels.count == 3)
        #expect(store.command(.focusDown)?.isEnabled == true)
        #expect(store.command(.focusUp)?.isEnabled == false)
    }

    @Test func aCommandThatNeedsInputOpensItsPrompt() throws {
        let store = makeStore()
        store.open("a")
        let rename = try #require(store.command(.renameTab))
        #expect(rename.id == PanelBuiltInCommand.renameTab.commandID)

        store.run(rename)
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == rename.id)
        #expect(store.renamingTabID == nil)

        let prompt = try #require(rename.prompt?())
        prompt.submit?("  Session ")
        #expect(store.tab?.customTitle == "Session")
        prompt.submit?("")
        #expect(store.tab?.customTitle == nil, "An empty name goes back to following the panel")

        store.dismissPalette()
        #expect(!store.isPalettePresented)
        #expect(store.palettePromptID == nil)
    }

    @Test func anEmptyTabShowsAPromptInPlace() {
        let store = makeStore()
        store.togglePalette()
        #expect(!store.isPalettePresented, "An empty tab already shows the palette")

        var ran = false
        let choose = PanelCommand(id: "choose", title: "Choose", prompt: { PanelCommandPrompt() })
        store.run(choose)
        #expect(store.palettePromptID == "choose")
        #expect(!store.isPalettePresented)

        store.run(PanelCommand(id: "off", title: "Off", isEnabled: false) { ran = true })
        #expect(!ran, "A command that can't run is ignored")

        // Filling the tab some other way leaves the prompt behind. It doesn't come back with the palette.
        store.open("a")
        store.togglePalette()
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == nil)
        store.togglePalette()
        #expect(!store.isPalettePresented)
    }

    @Test func withoutThePaletteRenamingHappensInTheTabBar() throws {
        var configuration = PanelConfiguration()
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

    @Test func theKeymapCanBeChanged() {
        var configuration = PanelConfiguration()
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
        let restored = try JSONDecoder().decode(PanelState<String>.self, from: data)
        #expect(restored == store.state)
    }
}

@MainActor
@Suite struct PanelCommandFilterTests {

    func section(
        _ title: String, _ titles: [String], suggested: Bool = false, enabled: Bool = true
    ) -> PanelCommandSection {
        PanelCommandSection(title, commands: titles.map { title in
            PanelCommand(id: title, title: title, isEnabled: enabled, isSuggested: suggested) {}
        })
    }

    @Test func anEmptyQueryListsEverythingThatCanRun() {
        let sections = [
            section("", ["Split Panel Right"]),
            section("History", ["Back"], enabled: false),
            section("Tabs", ["Go to Notes"]),
        ]
        let results = PanelCommandFilter.results(in: sections, matching: " ")
        #expect(results.map(\.title) == ["", "Tabs"])
        #expect(results.flatMap(\.commands).map(\.title) == ["Split Panel Right", "Go to Notes"])
    }

    @Test func anEmptyTabListsTheSuggestions() {
        let sections = [
            section("", ["Split Panel Right"]),
            section("", ["New File"], suggested: true),
            section("Recents", ["Books"], suggested: true),
            section("Later", ["Archive"], suggested: true, enabled: false),
        ]
        let results = PanelCommandFilter.results(in: sections, matching: "", listing: .suggested)
        #expect(results.map(\.title) == ["", "Recents"])
        #expect(results.flatMap(\.commands).map(\.title) == ["New File", "Books"])

        // With nothing suggested, the palette lists what it would anywhere else.
        let plain = [section("", ["Split Panel Right"])]
        let fallback = PanelCommandFilter.results(in: plain, matching: "", listing: .suggested)
        #expect(fallback.flatMap(\.commands).map(\.title) == ["Split Panel Right"])
    }

    @Test func aQueryKeepsMatchesThatCannotRun() {
        let sections = [section("", ["Back"], enabled: false), section("", ["Books"])]
        let results = PanelCommandFilter.results(in: sections, matching: "b", listing: .suggested)
        #expect(results.first?.commands.map(\.title) == ["Back", "Books"])
    }

    @Test func aQuerySearchesEveryCommandAndRanksTheResults() {
        let sections = [
            section("Shortcuts", ["Split Panel Right", "Split Panel Down", "Close Panel"]),
            section("Tabs", ["Go to Spring Notes"]),
        ]
        let results = PanelCommandFilter.results(in: sections, matching: "sp")
        #expect(results.count == 1)
        #expect(results.first?.title == "")
        #expect(results.first?.commands.map(\.title) == ["Split Panel Right", "Split Panel Down", "Go to Spring Notes", "Close Panel"])

        #expect(PanelCommandFilter.results(in: sections, matching: "zzz").isEmpty)
    }

    @Test func scoringFavorsPrefixesAndWordStarts() throws {
        let prefix = try #require(PanelCommandFilter.score("clo", in: "Close Panel"))
        let scattered = try #require(PanelCommandFilter.score("clo", in: "Command Palette Options"))
        #expect(prefix > scattered)

        #expect(PanelCommandFilter.score("spd", in: "Split Panel Down") != nil)
        #expect(PanelCommandFilter.score("xyz", in: "Split Panel Down") == nil)
        #expect(PanelCommandFilter.score("down split", in: "Split Panel Down") == nil)
    }

    @Test func keywordsMatchToo() {
        let command = PanelCommand(id: "a", title: "Books", keywords: ["library"]) {}
        let results = PanelCommandFilter.results(in: [PanelCommandSection("Recents", commands: [command])], matching: "lib")
        #expect(results.first?.commands.map(\.id) == ["a"])
    }
}

@Suite struct PanelTabReorderTests {

    func reorder(start: Int, current: Int? = nil, translation: CGFloat) -> PanelTabReorder {
        PanelTabReorder(start: start, current: current ?? start, count: 4, pitch: 100, translation: translation)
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

    @Test func withoutAWidthNothingMoves() {
        let unmeasured = PanelTabReorder(start: 1, current: 1, count: 3, pitch: 0, translation: 50)
        #expect(unmeasured.target == 1)
        #expect((0..<3).map(unmeasured.offset) == [0, 0, 0])
    }
}
