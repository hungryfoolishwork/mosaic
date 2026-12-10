import AppKit
import SwiftUI
import Testing

@testable import PaneKit

@MainActor
@Suite struct PaneAddressStoreTests {

    @Test func aPaneThatWentSomewhereByItselfKeepsTheFocusWhereItWas() throws {
        let store = PaneStore<String>()
        store.open("a")
        store.open("b", in: .split(.right))
        let first = try #require(store.tab?.panes.first?.id)
        let second = try #require(store.focusedPane?.id)

        store.pushRoute("a2", in: first)
        #expect(store.tab?.pane(first)?.route == "a2")
        #expect(store.tab?.pane(first)?.history.canGoBack == true)
        #expect(store.focusedPane?.id == second)

        // A minimized pane stays put away, where opening a route in it would bring it back.
        store.toggleFloating(first)
        store.minimize(first)
        store.pushRoute("a3", in: first)
        #expect(store.tab?.float(first)?.isMinimized == true)
        #expect(store.tab?.pane(first)?.route == "a3")
    }

    @Test func aRouteGoesByItsOwnIdentityUnlessItsDescriptionGivesAnother() {
        var description = PaneDescription<String>("Title")
        #expect(description.contentIdentity(of: "a") != description.contentIdentity(of: "b"))
        description.contentID = "same"
        #expect(description.contentIdentity(of: "a") == description.contentIdentity(of: "b"))
    }
}

extension PaneCommandPaletteKeyTests {

    /// The field a pane's title bar has for a route that is typed (`PaneAddress`).
    ///
    /// It is a part of `PaneCommandPaletteKeyTests` because it types into a field, and SwiftUI has one field
    /// editor for every window in the process. Tests that type run one at a time.
    @MainActor
    @Suite(.serialized) struct AddressField {

        /// Counts how often each pane's content was made.
        @MainActor
        @Observable final class Counter {
            var appearances: [UUID: Int] = [:]
        }

        @MainActor
        struct Shown {
            let store: PaneStore<String>
            let window: KeyWindow
            let counter: Counter

            var fields: [NSTextField] {
                func find(in view: NSView) -> [NSTextField] {
                    ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(find)
                }
                return window.contentView.map(find) ?? []
            }

            /// Waits for the title bar's field to be typed in, or to stop being.
            func waitForField(_ isShowing: Bool = true) async throws -> NSTextField? {
                for _ in 0..<100 where (fields.first?.currentEditor() != nil) != isShowing {
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect((fields.first?.currentEditor() != nil) == isShowing)
                return fields.first
            }

            /// The keys go to the field, as `Hosted` sends them.
            func keys(to field: NSTextField) -> Hosted {
                Hosted(shelf: Shelf([]), window: window, field: field)
            }
        }

        /// A route is a place, and "" is nowhere yet. A place's address is `at:` and its name. Typing
        /// "nowhere" leads nowhere.
        static func describe(_ route: String) -> PaneDescription<String> {
            var description = PaneDescription<String>(route.isEmpty ? "New" : route.capitalized)
            description.address = PaneAddress(
                title: route, text: route.isEmpty ? "" : "at:\(route)", placeholder: "Where to?"
            ) { typed in
                typed == "nowhere" ? nil : typed
            }
            description.contentID = "place"
            return description
        }

        private static var window: NSWindow?

        func show(_ store: PaneStore<String>) async throws -> Shown {
            _ = NSApplication.shared
            Self.window?.contentView = nil
            Self.window?.close()

            let counter = Counter()
            let panes = PanesView(store, describe: Self.describe) { context in
                Text(context.route)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { counter.appearances[context.paneID, default: 0] += 1 }
            }
            let window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: panes)
            window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
            window.orderFront(nil)
            window.makeKey()
            Self.window = window
            let shown = Shown(store: store, window: window, counter: counter)
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            return shown
        }

        @Test func aFieldWithNowhereToBeIsTypedInFromTheStart() async throws {
            let store = PaneStore<String>()
            store.open("")
            let shown = try await show(store)
            let field = try #require(try await shown.waitForField())
            #expect(field.stringValue == "")

            let keys = shown.keys(to: field)
            try await keys.type("moon")
            #expect(field.stringValue == "moon")
            try await keys.press(.return)
            #expect(store.focusedPane?.route == "moon")
            #expect(store.focusedPane?.history.canGoBack == true, "Going somewhere adds to the pane's history")
            _ = try await shown.waitForField(false)
            #expect(shown.fields.isEmpty, "The field shows where the pane is until it is clicked again")
        }

        @Test func whatLeadsNowhereStaysInTheFieldToBePutRight() async throws {
            let store = PaneStore<String>()
            store.open("")
            let shown = try await show(store)
            let field = try #require(try await shown.waitForField())
            let keys = shown.keys(to: field)
            try await keys.type("nowhere")
            try await keys.press(.return)
            #expect(store.focusedPane?.route == "")
            #expect(field.stringValue == "nowhere")
            #expect(field.currentEditor() != nil)

            // Nothing typed leads nowhere either.
            for _ in "nowhere" { try keys.send(.delete) }
            try await keys.press(.return)
            #expect(store.focusedPane?.route == "")
        }

        @Test func aCommandStartsTheTypingWithTheAddressSelected() async throws {
            let store = PaneStore<String>()
            store.open("moon")
            let shown = try await show(store)
            #expect(shown.fields.isEmpty, "A pane that is somewhere shows where, and isn't typed in")

            store.editAddress()
            let field = try #require(try await shown.waitForField())
            #expect(field.stringValue == "at:moon")
            #expect(field.currentEditor()?.selectedRange == NSRange(location: 0, length: 7))

            // What is typed replaces the address.
            let keys = shown.keys(to: field)
            try await keys.type("sun")
            try await keys.press(.return)
            #expect(store.focusedPane?.route == "sun")
        }

        @Test func aPaneThatLosesTheFocusGivesUpTheTyping() async throws {
            let store = PaneStore<String>()
            store.open("moon")
            store.open("", in: .split(.right))
            let shown = try await show(store)
            _ = try await shown.waitForField()

            store.focusNeighbor(.left)
            _ = try await shown.waitForField(false)
            #expect(shown.fields.isEmpty)

            // And takes it up again when it has the focus back, since it still has nowhere to be.
            store.focusNeighbor(.right)
            _ = try await shown.waitForField()
        }

        @Test func aPaneKeepsItsContentWhileItsRoutesShareAnIdentity() async throws {
            let store = PaneStore<String>()
            store.open("moon")
            let shown = try await show(store)
            let pane = try #require(store.focusedPane?.id)
            #expect(shown.counter.appearances[pane] == 1)

            store.open("sun")
            store.pushRoute("stars")
            store.goBack()
            try await Task.sleep(for: .milliseconds(200))
            #expect(store.focusedPane?.route == "sun")
            #expect(shown.counter.appearances[pane] == 1, "The same view shows each of them")
        }
    }
}
