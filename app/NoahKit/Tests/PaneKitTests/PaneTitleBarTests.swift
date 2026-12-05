import Foundation
import SwiftUI
import Testing

@testable import PaneKit

@Suite struct PaneTitleBarPartsTests {

    static let known: [PaneTitleBarPart] = [.navigation, .breadcrumb, .splitRight, .splitDown, .float, .minimize, .expand, .close]

    @Test func everythingShowsToBeginWith() {
        let parts = PaneTitleBarParts()
        for part in Self.known {
            #expect(parts.shows(part))
        }
        #expect(parts.hidden.isEmpty)
    }

    @Test(arguments: known)
    func togglingAPartHidesItAndShowsItAgain(part: PaneTitleBarPart) {
        var parts = PaneTitleBarParts()
        parts.toggle(part)
        #expect(!parts.shows(part))
        #expect(Self.known.filter { !parts.shows($0) } == [part], "The other parts stay as they were")

        parts.toggle(part)
        #expect(parts == PaneTitleBarParts())
    }

    @Test func theChoiceSurvivesCoding() throws {
        let parts = PaneTitleBarParts(hidden: [.navigation, .close])
        let data = try JSONEncoder().encode(parts)
        #expect(String(decoding: data, as: UTF8.self) == #"{"hidden":["close","navigation"]}"#)
        let restored = try JSONDecoder().decode(PaneTitleBarParts.self, from: data)
        #expect(restored == parts)
    }

    @Test func aPartThisVersionDoesNotKnowIsKeptWithTheRest() throws {
        // As a later version with a Pin button might save it.
        let saved = Data(#"{"hidden":["pin","splitDown"]}"#.utf8)
        var parts = try JSONDecoder().decode(PaneTitleBarParts.self, from: saved)
        #expect(!parts.shows(.splitDown))
        #expect(Self.known.filter { !parts.shows($0) } == [.splitDown])

        // Saving again from this version doesn't bring the unknown part back for the later one.
        parts.toggle(.close)
        let again = try JSONDecoder().decode(PaneTitleBarParts.self, from: JSONEncoder().encode(parts))
        #expect(again.hidden == [PaneTitleBarPart(rawValue: "pin"), .splitDown, .close])
    }

    @Test func aPartAddedLaterShowsUntilItIsHidden() throws {
        let float = PaneTitleBarPart(rawValue: "float")
        #expect(PaneTitleBarParts().shows(float))

        // Saved before the part existed.
        let saved = Data(#"{"hidden":["navigation"]}"#.utf8)
        let older = try JSONDecoder().decode(PaneTitleBarParts.self, from: saved)
        #expect(older.shows(float))
        // Saved by a version that recorded nothing yet.
        let empty = try JSONDecoder().decode(PaneTitleBarParts.self, from: Data("{}".utf8))
        #expect(empty == PaneTitleBarParts())
    }
}

@MainActor
@Suite struct PaneTitleBarContentTests {
    typealias Control = PaneTitleBarControl

    func content(
        _ density: PaneTitleBarDensity, hiding hidden: Set<PaneTitleBarPart> = [], allowsSplits: Bool = true
    ) -> PaneTitleBarContent {
        PaneTitleBarContent(parts: PaneTitleBarParts(hidden: hidden), density: density, allowsSplits: allowsSplits)
    }

    // MARK: The default

    @Test func theDefaultBarIsWhatItWasBeforeThereWasAChoice() {
        let regular = content(.regular)
        #expect(regular.showsNavigation)
        #expect(regular.breadcrumb == .titles)
        #expect(!regular.shortensTitle, "The regular bar only fits with the whole title")
        #expect(regular.buttons == [.splitRight, .splitDown, .float, .expand, .close])
        #expect(regular.menu.isEmpty)

        let compact = content(.compact)
        #expect(compact.showsNavigation)
        #expect(compact.breadcrumb == .icons)
        #expect(compact.shortensTitle)
        #expect(compact.menu == [.splitRight, .splitDown, .float, .expand])
        #expect(compact.buttons == [.close])

        let minimal = content(.minimal)
        #expect(minimal.showsNavigation)
        #expect(minimal.breadcrumb == .current)
        #expect(minimal.menu == [.splitRight, .splitDown, .float, .expand])
        #expect(minimal.buttons == [.close])

        let untitled = content(.untitled)
        #expect(untitled.showsNavigation)
        #expect(untitled.breadcrumb == nil)
        #expect(untitled.menu == [.splitRight, .splitDown, .float, .expand])
        #expect(untitled.buttons == [.close])

        let bare = content(.bare)
        #expect(!bare.showsNavigation)
        #expect(bare.breadcrumb == nil)
        #expect(bare.menu == [.splitRight, .splitDown, .float, .expand])
        #expect(bare.buttons == [.close])

        let menuOnly = content(.menuOnly)
        #expect(!menuOnly.showsNavigation)
        #expect(menuOnly.breadcrumb == nil)
        #expect(menuOnly.menu == [.splitRight, .splitDown, .float, .expand, .close], "The menu takes on the close button")
        #expect(menuOnly.buttons.isEmpty)
    }

    @Test(arguments: PaneTitleBarDensity.allCases)
    func withoutSplitsTheOnlyControlIsTheCloseButton(density: PaneTitleBarDensity) {
        let content = content(density, allowsSplits: false)
        #expect(content.buttons == [.close])
        #expect(content.menu.isEmpty, "There is no menu for the close button to go into")
    }

    // MARK: Hiding parts

    @Test(arguments: PaneTitleBarDensity.allCases)
    func hidingNavigationRemovesBackAndForward(density: PaneTitleBarDensity) {
        let hidden = content(density, hiding: [.navigation])
        let shown = content(density)
        #expect(!hidden.showsNavigation)
        #expect(hidden.breadcrumb == shown.breadcrumb)
        #expect(hidden.buttons == shown.buttons)
        #expect(hidden.menu == shown.menu)
    }

    @Test func hidingTheBreadcrumbKeepsTheCurrentTitle() {
        #expect(content(.regular, hiding: [.breadcrumb]).breadcrumb == .current)
        #expect(!content(.regular, hiding: [.breadcrumb]).shortensTitle)
        #expect(content(.compact, hiding: [.breadcrumb]).breadcrumb == .current)
        #expect(content(.minimal, hiding: [.breadcrumb]).breadcrumb == .current)
        // Where the bar has no room for a title, it still has none.
        #expect(content(.untitled, hiding: [.breadcrumb]).breadcrumb == nil)
        #expect(content(.regular, hiding: [.breadcrumb]).buttons == content(.regular).buttons)
        #expect(content(.regular, hiding: [.breadcrumb]).showsNavigation)
    }

    @Test(arguments: Control.allCases, PaneTitleBarDensity.allCases)
    func aHiddenControlIsNeitherOnTheBarNorInTheMenu(control: Control, density: PaneTitleBarDensity) {
        let hidden = content(density, hiding: [control.part])
        let shown = content(density)
        #expect(!hidden.buttons.contains(control))
        #expect(!hidden.menu.contains(control))
        // The controls that are left are all still there, in their order.
        #expect(hidden.menu + hidden.buttons == (shown.menu + shown.buttons).filter { $0 != control })
    }

    @Test func eachControlHidesFromTheRegularBarAndFromTheMenu() {
        #expect(content(.regular, hiding: [.splitRight]).buttons == [.splitDown, .float, .expand, .close])
        #expect(content(.regular, hiding: [.splitDown]).buttons == [.splitRight, .float, .expand, .close])
        #expect(content(.regular, hiding: [.float]).buttons == [.splitRight, .splitDown, .expand, .close])
        #expect(content(.regular, hiding: [.expand]).buttons == [.splitRight, .splitDown, .float, .close])
        #expect(content(.regular, hiding: [.close]).buttons == [.splitRight, .splitDown, .float, .expand])

        #expect(content(.compact, hiding: [.splitRight]).menu == [.splitDown, .float, .expand])
        #expect(content(.compact, hiding: [.splitDown]).menu == [.splitRight, .float, .expand])
        #expect(content(.compact, hiding: [.expand]).menu == [.splitRight, .splitDown, .float])
        #expect(content(.compact, hiding: [.close]).menu == [.splitRight, .splitDown, .float, .expand])
        #expect(content(.compact, hiding: [.close]).buttons.isEmpty)
    }

    @Test(arguments: PaneTitleBarDensity.allCases)
    func thereIsNoMenuWhenNothingIsLeftToPutInIt(density: PaneTitleBarDensity) {
        let content = content(density, hiding: [.splitRight, .splitDown, .float, .expand])
        #expect(content.menu.isEmpty)
        #expect(content.buttons == [.close], "With no menu to go into, the close button stays at every width")
    }

    @Test func aControlThatWouldBeAloneInTheMenuStaysAButton() {
        let narrow = content(.compact, hiding: [.splitRight, .splitDown, .float])
        #expect(narrow.menu.isEmpty)
        #expect(narrow.buttons == [.expand, .close])

        // At the narrowest the close button would join it, which makes a menu worth having.
        let narrowest = content(.menuOnly, hiding: [.splitRight, .splitDown, .float])
        #expect(narrowest.menu == [.expand, .close])
        #expect(narrowest.buttons.isEmpty)

        let alone = content(.menuOnly, hiding: [.splitRight, .splitDown, .float, .close])
        #expect(alone.menu.isEmpty)
        #expect(alone.buttons == [.expand])
    }

    @Test func aHiddenCloseButtonAppearsNowhereAtTheNarrowestWidth() {
        let content = content(.menuOnly, hiding: [.close])
        #expect(content.menu == [.splitRight, .splitDown, .float, .expand])
        #expect(content.buttons.isEmpty)
    }

    @Test(arguments: PaneTitleBarDensity.allCases)
    func withEverythingHiddenOnlyTheTitleIsLeft(density: PaneTitleBarDensity) {
        let content = content(density, hiding: [.navigation, .breadcrumb, .splitRight, .splitDown, .float, .minimize, .expand, .close])
        #expect(!content.showsNavigation)
        #expect(content.buttons.isEmpty)
        #expect(content.menu.isEmpty)
        let hasRoomForATitle = density == .regular || density == .compact || density == .minimal
        #expect(content.breadcrumb == (hasRoomForATitle ? .current : nil))
    }

    // MARK: Controls

    @Test func expandIsDisabledWhileAPaneIsOnItsOwn() throws {
        let store = PaneStore<String>()
        store.open("a")
        let alone = try #require(store.tab)
        let pane = try #require(alone.focusedPaneID)
        #expect(!Control.expand.isEnabled(for: pane, in: alone))
        // A pane on its own in the split can't leave it to float either, and only a floating pane minimizes.
        #expect(Control.allCases.filter { $0.isEnabled(for: pane, in: alone) } == [.splitRight, .splitDown, .close])

        store.split(.right)
        let split = try #require(store.tab)
        let second = try #require(split.focusedPaneID)
        #expect(Control.allCases.filter { $0.isEnabled(for: second, in: split) } == [.splitRight, .splitDown, .float, .expand, .close])
    }

    @Test func theExpandControlTurnsIntoRestoreWhileItsPaneIsExpanded() {
        #expect(Control.expand.title(isExpanded: false) == "Expand Pane")
        #expect(Control.expand.title(isExpanded: true) == "Restore Panes")
        #expect(Control.expand.symbol(isExpanded: false) != Control.expand.symbol(isExpanded: true))
        #expect(Control.close.title(isExpanded: true) == "Close Pane")
    }

    @Test func hidingEveryPartLeavesTheCommandsAndTheirShortcutsInPlace() throws {
        let store = PaneStore<String>()
        store.open("a")
        store.open("b")
        store.split(.right)
        let before = store.builtInCommands.map(\.id)

        store.titleBarParts = PaneTitleBarParts(hidden: [.navigation, .breadcrumb, .splitRight, .splitDown, .float, .minimize, .expand, .close])
        #expect(store.builtInCommands.map(\.id) == before)
        for kind in [PaneBuiltInCommand.splitRight, .splitDown, .expandPane, .closePane, .back, .forward] {
            let command = try #require(store.command(kind))
            #expect(command.shortcut == store.configuration.keymap[kind])
        }

        // The close button is gone from every pane, and the command still closes one.
        store.run(try #require(store.command(.closePane)))
        #expect(store.tab?.panes.map(\.route) == ["b"])
        store.run(try #require(store.command(.back)))
        #expect(store.focusedPane?.route == "a")
    }

    // MARK: The menu's rows

    @Test func theMenuListsThePartsInTheMocksOrderWithATickBesideEachOneShowing() {
        let sections = PaneTitleBarParts().menuSections(allowsSplits: true)
        // The menu draws a separator between one section and the next.
        #expect(sections.map { $0.map(\.title) } == [
            ["Navigation", "Breadcrumb"],
            ["Split Right", "Split Down", "Float", "Minimize", "Zoom", "Close"],
        ])
        #expect(sections.map { $0.map(\.part) } == [
            [.navigation, .breadcrumb],
            [.splitRight, .splitDown, .float, .minimize, .expand, .close],
        ])
        #expect(sections.joined().filter { !$0.isOn }.isEmpty)

        // A row for a button carries the button's icon.
        #expect(sections[0].map(\.symbol) == [nil, nil])
        #expect(sections[1].map(\.symbol) == Control.allCases.map { $0.symbol(isExpanded: false) })
    }

    @Test func aHiddenPartsRowHasNoTick() {
        let parts = PaneTitleBarParts(hidden: [.breadcrumb, .expand])
        let rows = parts.menuSections(allowsSplits: true).joined()
        #expect(rows.filter { !$0.isOn }.map(\.title) == ["Breadcrumb", "Zoom"])
        #expect(rows.count == 8, "A hidden part keeps its row, to bring it back from")
    }

    @Test func withoutSplitsTheMenuLeavesOutTheSplitAndZoomRows() {
        let sections = PaneTitleBarParts().menuSections(allowsSplits: false)
        #expect(sections.map { $0.map(\.title) } == [["Navigation", "Breadcrumb"], ["Close"]])
    }

    // MARK: One choice for every pane

    @Test func theStoreHoldsOneChoiceForEveryPaneTabAndWorkspace() {
        let store = PaneStore<String>(titleBarParts: PaneTitleBarParts(hidden: [.navigation]))
        #expect(!store.titleBarParts.shows(.navigation))

        store.addWorkspace("one")
        store.open("a")
        store.split(.right)
        store.open("b", in: .newTab)
        store.addWorkspace("two")
        store.open("c")
        store.titleBarParts.toggle(.close)

        // Nothing about the choice is kept with a pane, a tab or a workspace.
        #expect(store.titleBarParts.hidden == [.navigation, .close])
        store.selectWorkspace("one")
        #expect(store.titleBarParts.hidden == [.navigation, .close])
    }
}

#if os(macOS)
import AppKit

/// Puts a `PanesView` in a window that is never shown and asks it for the menu a right click would bring up.
@MainActor
@Suite struct PaneTitleBarMenuTests {

    @MainActor
    struct Hosted {
        let store: PaneStore<String>
        let window: NSWindow

        /// Lets SwiftUI catch up with a change to the store.
        func settle() {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }

        /// The menu a right click on the title bar row brings up, `x` points in from the window's leading edge.
        /// AppKit asks the view under the pointer for a menu, then each view above it.
        func menu(atX x: CGFloat) -> NSMenu? {
            guard let frame = window.contentView?.superview else { return nil }
            let point = NSPoint(x: x, y: frame.bounds.height - 26)
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
            var view = frame.hitTest(point)
            while let current = view, let event {
                if let menu = current.menu(for: event) { return menu }
                view = current.superview
            }
            return nil
        }

        /// Whether the view under the pointer there is the one a crumb with a menu takes its presses with.
        func hasCrumbPress(atX x: CGFloat) -> Bool {
            guard let frame = window.contentView?.superview else { return false }
            let view = frame.hitTest(NSPoint(x: x, y: frame.bounds.height - 26))
            return view.map { String(describing: type(of: $0)) } == "PressView"
        }
    }

    /// A window 1000 points wide with two panes side by side, each showing a route with a breadcrumb. There is
    /// one tab, so the panes' title bars are at the top of the window and the first holds the window buttons.
    func host(_ configuration: PaneConfiguration = PaneConfiguration()) -> Hosted {
        _ = NSApplication.shared
        let store = PaneStore<String>(configuration: configuration)
        store.open("left")
        store.open("right", in: .split(.right))

        let view = PanesView(store) { route in
            PaneDescription(route, icon: .symbol("doc"), ancestors: [
                PaneCrumb("Books", icon: .symbol("folder"), route: "books") { [PaneMenuItem("Books", route: "books")] },
            ])
        } content: { context in
            Text(context.route).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 300),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        // As `.windowStyle(.hiddenTitleBar)` sets a window up. Otherwise the title bar takes the clicks at the
        // top of the window for itself.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: view)
        let hosted = Hosted(store: store, window: window)
        hosted.settle()
        return hosted
    }

    /// Sends an item's action to its target, as choosing it in the menu would.
    func choose(_ item: NSMenuItem) {
        guard let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    func ticked(_ menu: NSMenu) -> [String] {
        menu.items.filter { $0.state == .on }.map(\.title)
    }

    // A place in each pane's title bar, between its breadcrumb and its controls.
    static let leftBar: CGFloat = 320
    static let rightBar: CGFloat = 780

    @Test func aRightClickAnywhereOnTheBarBringsUpTheMenu() throws {
        let hosted = host()
        let menu = try #require(hosted.menu(atX: Self.leftBar))
        #expect(menu.items.map { $0.isSeparatorItem ? "-" : $0.title } == [
            "Navigation", "Breadcrumb", "-", "Split Right", "Split Down", "Float", "Minimize", "Zoom", "Close",
        ])
        #expect(ticked(menu).count == 8)
        #expect(menu.items.map { $0.image != nil } == [false, false, false, true, true, true, true, true, true])

        // A crumb had no menu of its own for a right click, so the bar's menu comes up there too.
        let crumb = try #require(stride(from: CGFloat(0), to: Self.leftBar, by: 4).first(where: hosted.hasCrumbPress))
        #expect(!hosted.hasCrumbPress(atX: Self.leftBar))
        #expect(hosted.menu(atX: crumb)?.items.count == 9)
        #expect(hosted.menu(atX: Self.rightBar)?.items.count == 9)
    }

    @Test func choosingARowChangesEveryPane() throws {
        let hosted = host()
        let menu = try #require(hosted.menu(atX: Self.leftBar))
        choose(try #require(menu.items.last))
        #expect(hosted.store.titleBarParts.hidden == [.close])

        hosted.settle()
        let other = try #require(hosted.menu(atX: Self.rightBar))
        #expect(ticked(other) == ["Navigation", "Breadcrumb", "Split Right", "Split Down", "Float", "Minimize", "Zoom"])

        // Choosing it again brings the part back.
        choose(try #require(other.items.last))
        #expect(hosted.store.titleBarParts == PaneTitleBarParts())
    }

    @Test func theMenuStillComesUpWithEverythingHidden() throws {
        let hosted = host()
        hosted.store.titleBarParts = PaneTitleBarParts(hidden: [.navigation, .breadcrumb, .splitRight, .splitDown, .float, .minimize, .expand, .close])
        hosted.settle()

        for x in [Self.leftBar, Self.rightBar] {
            let menu = try #require(hosted.menu(atX: x))
            #expect(menu.items.count == 9)
            #expect(ticked(menu).isEmpty)
        }
    }

    @Test func withoutSplitsTheMenuHasNoSplitOrZoomRows() throws {
        var configuration = PaneConfiguration()
        configuration.allowsSplits = false
        let hosted = host(configuration)
        let menu = try #require(hosted.menu(atX: Self.leftBar))
        #expect(menu.items.map { $0.isSeparatorItem ? "-" : $0.title } == ["Navigation", "Breadcrumb", "-", "Close"])
    }

    @Test func thereIsNoMenuWhenTheBarCannotBeCustomized() {
        var configuration = PaneConfiguration()
        configuration.allowsTitleBarCustomization = false
        let hosted = host(configuration)
        #expect(hosted.menu(atX: Self.leftBar) == nil)
        #expect(hosted.menu(atX: Self.rightBar) == nil)
    }
}
#endif
