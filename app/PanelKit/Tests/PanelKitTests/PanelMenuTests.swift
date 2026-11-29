#if os(macOS)
import AppKit
import Testing

@testable import PanelKit

@MainActor
@Suite struct PanelMenuTests {

    /// Sends an item's action to its target, as choosing it in the menu would.
    func choose(_ item: NSMenuItem) {
        guard let action = item.action else { return }
        _ = item.target?.perform(action, with: item)
    }

    @Test func itemsBecomeMenuItemsThatNavigate() {
        var selected: [String] = []
        let menu = PanelMenuBuilder.menu(
            [
                PanelMenuItem("Notes", route: "notes"),
                PanelMenuItem("Heading"),
            ],
            colorScheme: .light
        ) { selected.append($0) }

        #expect(menu.items.map(\.title) == ["Notes", "Heading"])
        #expect(menu.items[0].isEnabled)
        #expect(!menu.items[1].isEnabled, "An item with nowhere to go is disabled")

        choose(menu.items[0])
        #expect(selected == ["notes"])
    }

    @Test func submenusLoadOnlyWhenTheyOpen() throws {
        var loads = 0
        var selected: [String] = []
        let menu = PanelMenuBuilder.menu(
            [
                PanelMenuItem("Books", route: "books") {
                    loads += 1
                    return [PanelMenuItem("Chapter 1", route: "books/1"), PanelMenuItem("Drafts", route: "books/drafts") { [] }]
                },
            ],
            colorScheme: .light
        ) { selected.append($0) }

        let submenu = try #require(menu.items[0].submenu)
        #expect(loads == 0)
        #expect(submenu.items.isEmpty)

        // AppKit asks the delegate just before it shows a menu.
        submenu.delegate?.menuNeedsUpdate?(submenu)
        submenu.delegate?.menuNeedsUpdate?(submenu)
        #expect(loads == 1)
        #expect(submenu.items.map(\.title) == ["Chapter 1", "Drafts"])

        choose(submenu.items[0])
        #expect(selected == ["books/1"])

        // A folder can be chosen itself as well as opened.
        #expect(menu.items[0].action != nil)

        let empty = try #require(submenu.items[1].submenu)
        empty.delegate?.menuNeedsUpdate?(empty)
        #expect(empty.items.map(\.title) == ["No Items"])
        #expect(empty.items[0].isEnabled == false)
    }
}
#endif
