#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import PaneKit

/// Draws a `PanesView` in a window that is never shown and reads how bright each pane comes out.
@MainActor
@Suite struct PaneFocusDimTests {

    /// How bright a pane is drawn, from 0 to 1: where it shows something black, and where its surface is bare.
    struct Shades: Equatable {
        var content: CGFloat
        var surface: CGFloat
    }

    @Test func whatIsInAPaneWithoutFocusIsDimmedAndItsSurfaceIsNot() throws {
        _ = NSApplication.shared
        let store = PaneStore<String>()
        store.open("a")
        let left = try #require(store.focusedPane?.id)
        store.open("b", in: .split(.right))

        // Black over the top half of each pane, and nothing over the bottom half, where its surface shows.
        let view = PanesView(store) { PaneDescription($0) } content: { _ in
            VStack(spacing: 0) {
                Color.black
                Color.clear
            }
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)

        /// Each pane as it is drawn, once a change of focus has had time to fade in.
        func panes() throws -> (left: Shades, right: Shades) {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let host = try #require(window.contentView)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            func brightness(x: Int, y: Int) throws -> CGFloat {
                try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.genericGray)).whiteComponent
            }
            // A pane's middle column, in the black part and in the bare part below it.
            func shades(atX x: Int) throws -> Shades {
                Shades(
                    content: try brightness(x: x, y: bitmap.pixelsHigh * 3 / 10),
                    surface: try brightness(x: x, y: bitmap.pixelsHigh * 8 / 10)
                )
            }
            return (try shades(atX: bitmap.pixelsWide / 4), try shades(atX: bitmap.pixelsWide * 3 / 4))
        }

        let before = try panes()
        #expect(before.right.content < before.right.surface, "The black shows against the surface, light or dark")
        #expect(before.left.content > before.right.content, "What is in the pane without focus fades into its surface")
        #expect(before.left.content < before.left.surface, "It is dimmed, not gone")
        #expect(before.left.surface == before.right.surface, "The surface is the same with focus and without")

        store.focus(left)
        let after = try panes()
        #expect(after.left == before.right && after.right == before.left, "The dimming goes where the focus isn't")
    }
}
#endif
