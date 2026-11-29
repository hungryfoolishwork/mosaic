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

    func section(_ title: String, _ titles: [String], suggested: Bool = true) -> PanelCommandSection {
        PanelCommandSection(title, commands: titles.map { title in
            PanelCommand(id: title, title: title, isSuggested: suggested) {}
        })
    }

    @Test func anEmptyQueryListsSuggestionsInTheirSections() {
        let sections = [
            section("Shortcuts", ["Split Panel Right"]),
            section("Tabs", ["Go to Notes"], suggested: false),
        ]
        let results = PanelCommandFilter.results(in: sections, matching: " ")
        #expect(results.map(\.title) == ["Shortcuts"])
    }

    @Test func aQuerySearchesEveryCommandAndRanksTheResults() {
        let sections = [
            section("Shortcuts", ["Split Panel Right", "Split Panel Down", "Close Panel"]),
            section("Tabs", ["Go to Spring Notes"], suggested: false),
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
